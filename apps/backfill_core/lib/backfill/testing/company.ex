# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Company do
  @moduledoc "Safe lifecycle operations for scenario-created companies."

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Tenants
  alias Backfill.Testing.{Audit, Environment, EvidenceWriter, Runner, Scenario, ScenarioRegistry}

  @spec create(String.t(), keyword()) :: {:ok, Runner.run_result()} | {:error, term()}
  def create(scenario_id, opts \\ []) do
    Environment.ensure_allowed!()

    with {:ok, scenario} <- Scenario.load_id(scenario_id),
         {:ok, result} <- Runner.run(scenario, opts) do
      {:ok, result}
    else
      {:error, reason, result} -> {:error, {reason, result}}
      {:error, reason} -> {:error, reason}
    end
  end

  @spec list() :: [map()]
  def list do
    Environment.ensure_allowed!()

    Tenants.list_tenants()
    |> Enum.filter(&String.starts_with?(&1.slug || "", Runner.scenario_slug_prefix()))
    |> Enum.map(&summary/1)
  end

  @spec inspect_company(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def inspect_company(tenant_id, opts \\ []) do
    Environment.ensure_allowed!()

    with {:ok, tenant} <- Tenants.get_tenant(tenant_id),
         :ok <- ensure_scenario_company(tenant) do
      audit =
        Audit.run(tenant, Audit.default_checks(),
          as_of: Keyword.get(opts, :as_of, Date.utc_today()),
          expected_quarantine_ids: Keyword.get(opts, :expected_quarantine_ids, []),
          expected_inbox_task_ids: Keyword.get(opts, :expected_inbox_task_ids, [])
        )

      result = Map.put(summary(tenant), :audit, audit)

      if output_dir = opts[:evidence_dir] do
        EvidenceWriter.write_json!(result, Path.join(output_dir, "audit.json"))
      end

      {:ok, result}
    end
  end

  @spec destroy(String.t()) :: :ok | {:error, term()}
  def destroy(tenant_id) do
    Environment.ensure_allowed!()

    with {:ok, tenant} <- Tenants.get_tenant(tenant_id),
         :ok <- ensure_scenario_company(tenant),
         {_deleted_jobs, nil} <-
           Repo.delete_all(
             from(job in Oban.Job, where: fragment("?->>'tenant_id'", job.args) == ^tenant_id)
           ),
         {:ok, _destroyed} <- Tenants.delete_tenant(tenant) do
      :ok
    end
  end

  @spec reset(String.t(), String.t(), keyword()) :: {:ok, Runner.run_result()} | {:error, term()}
  def reset(tenant_id, scenario_id, opts \\ []) do
    with :ok <- destroy(tenant_id) do
      create(scenario_id, opts)
    end
  end

  @spec scenarios() :: [map()]
  def scenarios do
    ScenarioRegistry.list()
    |> Enum.map(fn scenario ->
      %{
        id: scenario.id,
        description: scenario.description,
        tags: scenario.tags,
        hash: scenario.hash
      }
    end)
  end

  defp ensure_scenario_company(tenant) do
    if String.starts_with?(tenant.slug || "", Runner.scenario_slug_prefix()) do
      :ok
    else
      {:error, :not_a_scenario_company}
    end
  end

  defp summary(tenant) do
    base_url = System.get_env("BACKFILL_APP_URL") || "http://localhost:4000"

    %{
      tenant_id: tenant.id,
      name: tenant.name,
      slug: tenant.slug,
      functional_currency: tenant.functional_currency,
      currency_capability: tenant.currency_capability,
      posting_mode: tenant.posting_mode,
      url: base_url <> "/"
    }
  end
end
