# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.RecurringTemplateJobInventory do
  @moduledoc """
  Builds a read-only, aggregate preflight for recurring-template jobs.

  The report exposes no job IDs, template IDs, payloads, digests, timestamps, or
  tenant IDs. It distinguishes authenticated Invoice and VendorBill work,
  mechanically retired pre-v1 identities, malformed/orphaned jobs, and terminal
  historical rows.
  """

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.Finance.RecurringTemplate
  alias Backfill.TenantContext
  alias Backfill.Workers.RecurringTemplateInstantiateWorker

  @executable_states ~w(available scheduled retryable executing)
  @schema_version 1

  @doc "Returns aggregate job identity classifications for one tenant."
  @spec report(Ecto.UUID.t()) :: {:ok, map()} | {:error, term()}
  def report(tenant_id) when is_binary(tenant_id) do
    case Ecto.UUID.cast(tenant_id) do
      {:ok, _uuid} -> TenantContext.with(tenant_id, fn -> {:ok, build_report(tenant_id)} end)
      :error -> {:error, :invalid_tenant_id}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end

  def report(_tenant_id), do: {:error, :invalid_tenant_id}

  defp build_report(tenant_id) do
    jobs =
      Oban.Job
      |> where(
        [job],
        job.worker == ^inspect(RecurringTemplateInstantiateWorker) and
          fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
      )
      |> select([job], %{args: job.args, state: job.state})
      |> Repo.all()

    resources = template_resources(tenant_id, jobs)

    rows =
      jobs
      |> Enum.map(fn job ->
        resource = Map.get(resources, job.args["template_id"], "missing")
        identity = identity_class(job.args, resource)
        state = to_string(job.state)

        %{
          "disposition" => disposition(identity, state),
          "identity" => identity,
          "resource" => resource,
          "state" => state
        }
      end)
      |> Enum.frequencies()
      |> Enum.map(fn {row, count} -> Map.put(row, "count", count) end)
      |> Enum.sort_by(&{&1["disposition"], &1["resource"], &1["state"], &1["identity"]})

    %{
      "blocking_total" => count_disposition(rows, "blocking_"),
      "dependency_blocked_total" => count_disposition(rows, "dependency_blocked_"),
      "executable_states" => @executable_states,
      "historical_total" => count_disposition(rows, "historical_"),
      "retained_total" => count_disposition(rows, "retained_"),
      "rows" => rows,
      "schema_version" => @schema_version,
      "total" => length(jobs),
      "worker" => inspect(RecurringTemplateInstantiateWorker)
    }
  end

  defp identity_class(
         %{"entity_type" => "vendor_bill", "schema_version" => 1} = args,
         resource
       )
       when resource in ["vendor_bill", "missing"] do
    if authenticated_v1_identity?(args) do
      if resource == "vendor_bill",
        do: "authenticated_vendor_bill_v1",
        else: "authenticated_vendor_bill_v1_orphan"
    else
      "malformed"
    end
  end

  defp identity_class(%{"entity_type" => _entity_type, "schema_version" => 1}, _resource),
    do: "malformed"

  defp identity_class(
         %{"schema_version" => 1} = args,
         resource
       )
       when resource in ["invoice", "missing"] do
    if authenticated_v1_identity?(args) do
      if resource == "invoice",
        do: "authenticated_v1",
        else: "authenticated_v1_orphan"
    else
      "malformed"
    end
  end

  defp identity_class(%{"schema_version" => _version}, _resource), do: "malformed"

  defp identity_class(
         %{
           "execution_lane" => "vendor_bill_legacy_unsupported",
           "template_id" => template_id,
           "tenant_id" => tenant_id
         } = args,
         resource
       )
       when map_size(args) == 3 and is_binary(template_id) and is_binary(tenant_id) do
    case resource do
      "vendor_bill" -> "pre_v1_vendor_bill_explicit"
      "missing" -> "pre_v1_vendor_bill_orphan"
      _other -> "malformed"
    end
  end

  defp identity_class(
         %{"template_id" => template_id, "tenant_id" => tenant_id} = args,
         resource
       )
       when map_size(args) == 2 and is_binary(template_id) and is_binary(tenant_id) do
    case resource do
      "invoice" -> "pre_v1_invoice"
      "vendor_bill" -> "pre_v1_vendor_bill_queued"
      "missing" -> "legacy_orphan"
      _other -> "malformed"
    end
  end

  defp identity_class(_args, _resource), do: "malformed"

  defp disposition(_identity, state) when state not in @executable_states,
    do: "historical_non_executable"

  defp disposition("authenticated_v1", _state), do: "authenticated_pending"
  defp disposition("authenticated_v1_orphan", _state), do: "authenticated_orphan"

  defp disposition("authenticated_vendor_bill_v1", _state),
    do: "authenticated_pending"

  defp disposition("authenticated_vendor_bill_v1_orphan", _state),
    do: "blocking_orphaned"

  defp disposition("pre_v1_invoice", _state), do: "blocking_retired_invoice"
  defp disposition("legacy_orphan", _state), do: "blocking_orphaned"

  defp disposition(identity, _state)
       when identity in ["pre_v1_vendor_bill_explicit", "pre_v1_vendor_bill_queued"],
       do: "blocking_retired_vendor_bill"

  defp disposition("pre_v1_vendor_bill_orphan", _state), do: "blocking_orphaned"
  defp disposition("malformed", _state), do: "blocking_invalid"

  defp authenticated_v1_identity?(%{
         "scheduled_at" => scheduled_at,
         "template_digest" => digest,
         "template_id" => template_id,
         "tenant_id" => tenant_id
       })
       when is_binary(scheduled_at) and is_binary(template_id) and is_binary(tenant_id) and
              is_binary(digest) do
    with {:ok, _template_uuid} <- Ecto.UUID.cast(template_id),
         {:ok, _tenant_uuid} <- Ecto.UUID.cast(tenant_id),
         {:ok, _datetime, 0} <- DateTime.from_iso8601(scheduled_at) do
      Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)
    else
      _invalid -> false
    end
  end

  defp authenticated_v1_identity?(_args), do: false

  defp count_disposition(rows, prefix) do
    Enum.reduce(rows, 0, fn row, count ->
      if String.starts_with?(row["disposition"], prefix),
        do: count + row["count"],
        else: count
    end)
  end

  defp template_resources(tenant_id, jobs) do
    template_ids =
      jobs
      |> Enum.map(& &1.args["template_id"])
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    if template_ids == [] do
      %{}
    else
      RecurringTemplate
      |> where(
        [template],
        template.tenant_id == ^tenant_id and template.id in ^template_ids
      )
      |> select([template], {template.id, template.entity_type})
      |> Repo.all()
      |> Map.new(fn {template_id, entity_type} ->
        {template_id, to_string(entity_type)}
      end)
    end
  end
end
