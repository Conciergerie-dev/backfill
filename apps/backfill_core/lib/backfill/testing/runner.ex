# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Runner do
  @moduledoc """
  Provisions and executes versioned test-company scenarios against the real app.
  """

  alias Backfill.COA.Templates
  alias Backfill.Domains.Platform
  alias Backfill.TenantContext
  alias Backfill.Tenants
  alias Backfill.Testing.{Audit, Environment, Evidence, EvidenceWriter, InputResolver, Paths}
  alias Backfill.Testing.{RunContext, Scenario, StepAdapter}

  @scenario_slug_prefix "scenario-"

  @type run_result :: %{
          context: RunContext.t(),
          evidence: map(),
          paths: map()
        }

  @spec run(Scenario.t(), keyword()) :: {:ok, run_result()} | {:error, term(), run_result()}
  def run(%Scenario{} = scenario, opts \\ []) do
    Environment.ensure_allowed!()

    context = RunContext.new(scenario, opts)

    evidence =
      Evidence.new(context.run_id, scenario, metadata: %{"clock" => scenario.data["clock"]})

    case provision(context, opts) do
      {:ok, provisioned} -> execute(provisioned, evidence, opts)
      {:error, reason, failed_context} -> finish_error(failed_context, evidence, reason, opts)
    end
  end

  @spec scenario_slug_prefix() :: String.t()
  def scenario_slug_prefix, do: @scenario_slug_prefix

  defp provision(context, opts) do
    tenant_data = context.scenario.data["tenant"]
    slug = tenant_slug(context, Keyword.get(opts, :slug))

    attrs = %{
      "name" => Keyword.get(opts, :name, tenant_data["name"] || context.scenario.description),
      "slug" => slug,
      "country" => tenant_data["country"],
      "functional_currency" => tenant_data["functional_currency"],
      "posting_mode" => tenant_data["posting_mode"] || "auto_post",
      "approval_settings" => tenant_data["approval_settings"] || %{},
      "timezone" => tenant_data["timezone"] || "UTC"
    }

    with {:ok, tenant} <- Tenants.create_tenant(attrs),
         {:ok, tenant} <- transition_currency_capability(tenant, tenant_data),
         :ok <- apply_chart(tenant.id, context.scenario.data["chart_of_accounts"]),
         :ok <- attach_reviewer(tenant, Keyword.get(opts, :email)) do
      {:ok, %{context | tenant: tenant} |> RunContext.put_alias("tenant", tenant)}
    else
      {:error, reason} -> {:error, {:provision_failed, reason}, context}
    end
  end

  defp transition_currency_capability(tenant, %{"currency_capability" => "single_currency"}),
    do: {:ok, tenant}

  defp transition_currency_capability(tenant, tenant_data) do
    capability = String.to_existing_atom(tenant_data["currency_capability"])

    Platform.transition_tenant_currency_capability(tenant, capability,
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp apply_chart(_tenant_id, nil), do: :ok

  defp apply_chart(tenant_id, %{"template" => template}) do
    case Templates.apply_template(tenant_id, template) do
      {:ok, _accounts} -> :ok
      {:error, reason} -> {:error, {:chart_of_accounts, reason}}
    end
  end

  defp attach_reviewer(_tenant, nil), do: :ok

  defp attach_reviewer(tenant, email) do
    case Backfill.Accounts.get_user_by_email(email) do
      nil ->
        {:error, {:reviewer_not_found, email}}

      user ->
        case Platform.get_tenant_user_for_user_and_tenant(user.id, tenant.id,
               tenant: tenant.id,
               authorize?: false
             ) do
          {:ok, _membership} ->
            :ok

          _not_found ->
            create_reviewer_membership(user.id, tenant.id)
        end
    end
  end

  defp create_reviewer_membership(user_id, tenant_id) do
    case Platform.create_tenant_user(
           %{user_id: user_id, tenant_id: tenant_id, role: :admin},
           tenant: tenant_id,
           authorize?: false
         ) do
      {:ok, _membership} -> :ok
      {:error, reason} -> {:error, {:reviewer_membership, reason}}
    end
  end

  defp execute(context, evidence, opts) do
    context.scenario.data["steps"]
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, context, evidence}, fn {step, index},
                                                      {:ok, current, current_evidence} ->
      adapter = step["use"]

      try do
        input = InputResolver.resolve_step!(step, current)

        step_result =
          TenantContext.with(current.tenant.id, fn ->
            StepAdapter.run(adapter, input, current, step_index: index)
          end)

        case step_result do
          {:ok, result} ->
            if step["expect"] == "quarantine" do
              handle_step_error(
                current,
                current_evidence,
                step,
                index,
                {:expected_quarantine_not_observed, adapter}
              )
            else
              updated = record_step(current, step, index, result)

              check = step_check(index, adapter, "passed", "step completed", result)
              {:cont, {:ok, updated, Evidence.add_check(current_evidence, check)}}
            end

          {:error, reason} ->
            handle_step_error(current, current_evidence, step, index, reason)
        end
      rescue
        error -> handle_step_error(current, current_evidence, step, index, error)
      end
    end)
    |> case do
      {:ok, finished_context, finished_evidence} ->
        expected_quarantine_ids =
          finished_context.results
          |> Enum.filter(&(&1["expect"] == "quarantine"))
          |> Enum.map(&get_in(&1, ["result", "quarantine_id"]))
          |> Enum.reject(&is_nil/1)

        audit =
          Audit.run(
            finished_context.tenant,
            finished_context.scenario.data["assertions"],
            as_of: DateTime.to_date(finished_context.clock),
            expected_quarantine_ids: expected_quarantine_ids
          )

        finished_evidence =
          Enum.reduce(audit["checks"], finished_evidence, &Evidence.add_check(&2, &1))

        aliases = serializable_aliases(finished_context.aliases)
        output_dir = Keyword.get(opts, :evidence_dir, Paths.evidence_dir(finished_context.run_id))
        audit_path = EvidenceWriter.write_json!(audit, Path.join(output_dir, "invariants.json"))

        final_evidence =
          finished_evidence
          |> put_in(["metadata", "tenant_id"], finished_context.tenant.id)
          |> put_in(["metadata", "aliases"], aliases)
          |> Evidence.add_artifact(%{
            "type" => "invariants",
            "path" => audit_path,
            "status" => audit["status"]
          })
          |> Evidence.finish()

        paths = write_evidence(final_evidence, finished_context.run_id, opts)
        result = %{context: finished_context, evidence: final_evidence, paths: paths}

        if final_evidence["status"] == "passed" do
          {:ok, result}
        else
          {:error, {:audit_failed, blocking_check_ids(final_evidence)}, result}
        end

      {:error, failed_context, failed_evidence, reason} ->
        finish_error(failed_context, failed_evidence, reason, opts)
    end
  end

  defp handle_step_error(context, evidence, step, index, reason) do
    expected = step["expect"]

    if expected == "quarantine" and quarantine_error?(reason) do
      result = quarantine_result(reason)
      updated = record_step(context, step, index, result)
      check = step_check(index, step["use"], "passed", "expected quarantine observed", result)
      {:cont, {:ok, updated, Evidence.add_check(evidence, check)}}
    else
      check = step_check(index, step["use"], "error", inspect(reason), error_actual(reason))
      {:halt, {:error, context, Evidence.add_check(evidence, check), reason}}
    end
  end

  defp record_step(context, step, index, result) do
    context =
      case {step["use"], result} do
        {"tenant.complete_onboarding", %Backfill.Resources.Tenant{} = tenant} ->
          %{context | tenant: tenant}
          |> RunContext.put_alias("tenant", tenant)

        _other ->
          context
      end

    context =
      if alias_name = step["as"] do
        RunContext.put_alias(context, alias_name, result)
      else
        context
      end

    RunContext.append_result(context, %{
      "index" => index,
      "adapter" => step["use"],
      "alias" => step["as"],
      "expect" => step["expect"],
      "result" => serializable_result(result)
    })
  end

  defp step_check(index, adapter, status, message, result) do
    %{
      "id" => "scenario.step.#{index}.#{adapter}",
      "status" => status,
      "severity" => "error",
      "message" => message,
      "actual" => serializable_result(result)
    }
  end

  defp finish_error(context, evidence, reason, opts) do
    evidence =
      evidence
      |> put_in(["metadata", "tenant_id"], context.tenant && context.tenant.id)
      |> put_in(["metadata", "error"], inspect(reason))
      |> ensure_error_check(reason)
      |> Evidence.finish()

    paths = write_evidence(evidence, context.run_id, opts)
    {:error, reason, %{context: context, evidence: evidence, paths: paths}}
  end

  defp ensure_error_check(evidence, reason) do
    if Enum.any?(evidence["checks"], &(&1["status"] in ["failed", "error"])) do
      evidence
    else
      Evidence.add_check(evidence, %{
        "id" => "scenario.provision",
        "status" => "error",
        "severity" => "error",
        "message" => inspect(reason)
      })
    end
  end

  defp blocking_check_ids(evidence) do
    evidence["checks"]
    |> Enum.filter(fn check ->
      check["severity"] == "error" and check["status"] in ["failed", "error"]
    end)
    |> Enum.map(& &1["id"])
  end

  defp write_evidence(evidence, run_id, opts) do
    output_dir = Keyword.get(opts, :evidence_dir, Paths.evidence_dir(run_id))
    EvidenceWriter.write!(evidence, output_dir)
  end

  defp tenant_slug(context, nil) do
    suffix = context.run_id |> String.replace("-", "") |> String.slice(0, 10)
    "#{@scenario_slug_prefix}#{String.replace(context.scenario.id, "_", "-")}-#{suffix}"
  end

  defp tenant_slug(_context, slug), do: slug

  defp quarantine_error?({:invalid_payload, _errors, %{quarantine_id: id}}), do: not is_nil(id)
  defp quarantine_error?({:processing_failed, %{quarantine_id: id}}), do: not is_nil(id)
  defp quarantine_error?(_reason), do: false

  defp quarantine_result({:invalid_payload, _errors, metadata}), do: metadata
  defp quarantine_result({:processing_failed, metadata}), do: metadata

  defp error_actual({:semantic_round_trip_failed, result}) when is_map(result), do: result
  defp error_actual({:round_trip_job_drain_failed, result}) when is_map(result), do: result
  defp error_actual(_reason), do: %{}

  defp serializable_aliases(aliases) do
    Map.new(aliases, fn {name, value} -> {name, serializable_result(value)} end)
  end

  defp serializable_result(%Decimal{} = value), do: Decimal.to_string(value)
  defp serializable_result(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp serializable_result(%Date{} = value), do: Date.to_iso8601(value)

  defp serializable_result(value) when is_struct(value) do
    value
    |> Map.from_struct()
    |> Map.take([:id, :document_id, :document_version_id, :payload_hash, :connection_id, :slug])
    |> serializable_result()
  end

  defp serializable_result(value) when is_map(value) do
    value
    |> Enum.map(fn {key, nested} -> {to_string(key), serializable_result(nested)} end)
    |> Map.new()
  end

  defp serializable_result(value) when is_list(value), do: Enum.map(value, &serializable_result/1)
  defp serializable_result(value) when is_atom(value), do: Atom.to_string(value)

  defp serializable_result(value) when is_binary(value) or is_number(value) or is_nil(value),
    do: value

  defp serializable_result(value), do: inspect(value)
end
