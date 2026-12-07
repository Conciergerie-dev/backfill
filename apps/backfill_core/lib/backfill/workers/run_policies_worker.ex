# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RunPoliciesWorker do
  @moduledoc """
  Oban worker that executes policies for a canonical document version.

  Triggered by document reactors after successful version persistence. Loads the version
  and runs all applicable policies through the Engine. Uses version.document_type to
  determine which policies apply (no need to load the parent document).

  ## Telemetry

  Emits `[:backfill, :policy, :enqueued]` when `enqueue/3` is called with:
  - `document_type` - The type of document (e.g., "invoice", "payment")
  - `version_id` - UUID of the canonical version
  - `tenant_id` - UUID of the tenant
  """
  use Oban.Worker,
    queue: :policy_dispatch,
    tags: ["policies"],
    unique: [period: :infinity, fields: [:worker, :args]]

  alias Backfill.Domains.Document
  alias Backfill.Policies.Engine
  alias Backfill.Provenance.StoredIntegrity
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Telemetry
  require Logger

  @doc """
  Enqueue policy execution for a version with telemetry.

  Preferred over calling `new/1` and `Oban.insert/1` directly as it
  emits telemetry for monitoring policy coverage.

  ## Parameters
  - `version` - The CanonicalVersion struct (must have `id` and `document_type`)
  - `tenant_id` - UUID of the tenant

  ## Returns
  The result of `Oban.insert/1`
  """
  @spec enqueue(map(), String.t() | Ecto.UUID.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue(%{id: version_id, document_type: document_type} = version, tenant_id) do
    args =
      %{version_id: version_id, tenant_id: tenant_id}
      |> maybe_put(:mutation_id, Map.get(version, :mutation_id))

    args
    |> new(meta: %{tenant_id: tenant_id, document_type: to_string(document_type)})
    |> Oban.insert()
    |> case do
      {:ok, _job} = result ->
        Telemetry.policy_enqueued(document_type, version_id, tenant_id)
        result

      {:error, _reason} = error ->
        error
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"version_id" => version_id, "tenant_id" => tenant_id} = args}) do
    Backfill.TenantContext.with(tenant_id, fn -> run_version(args, tenant_id, version_id) end)
  end

  # Catch-all clause for missing or invalid arguments
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) when is_binary(tenant_id), do: :ok

  def perform(%Oban.Job{}),
    do: raise("Missing required 'tenant_id' in job arguments. Cannot set RLS context.")

  defp run_version(args, tenant_id, version_id) do
    Logger.info("Starting policy execution for version #{version_id} (Tenant: #{tenant_id})")

    # No need to load :document - Engine uses version.document_type directly
    case Document.get_canonical_document_version(version_id, tenant: tenant_id) do
      {:ok, version} ->
        with :ok <- authenticate_occurrence(version, args),
             {:ok, results} <- Engine.run_for_canonical(version) do
          require_policy_success(results)
        end

      {:error, reason} ->
        Logger.error("Failed to load version #{version_id}: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp authenticate_occurrence(%{mutation_id: nil}, %{"mutation_id" => _claimed}),
    do: {:error, :policy_occurrence_missing}

  defp authenticate_occurrence(%{mutation_id: nil}, _legacy_args), do: :ok

  defp authenticate_occurrence(version, %{"mutation_id" => mutation_id})
       when is_binary(mutation_id) do
    mutation =
      Repo.with_tenant(version.tenant_id, fn -> Repo.get(CanonicalMutation, mutation_id) end)

    cond do
      is_nil(mutation) ->
        {:error, :policy_occurrence_missing}

      mutation.tenant_id != version.tenant_id or mutation.document_id != version.document_id ->
        {:error, :policy_occurrence_tenant_or_document_mismatch}

      mutation.outcome != :version_created or mutation.result_version_id != version.id ->
        {:error, :policy_occurrence_version_mismatch}

      version.mutation_id != mutation.id ->
        {:error, :policy_occurrence_reciprocal_link_mismatch}

      mutation.result_content_hash != StoredIntegrity.content_hash(version) ->
        {:error, :policy_occurrence_content_hash_mismatch}

      true ->
        :ok
    end
  rescue
    ArgumentError -> {:error, :policy_occurrence_content_hash_mismatch}
  end

  defp authenticate_occurrence(%{mutation_id: mutation_id}, _args) when is_binary(mutation_id),
    do: {:error, :policy_occurrence_job_authority_missing}

  defp require_policy_success(results) when is_list(results) do
    case Enum.find(results, &match?({:error, _reason}, &1)) do
      {:error, reason} -> {:error, {:policy_execution_failed, reason}}
      nil -> :ok
    end
  end

  defp require_policy_success({:error, reason}), do: {:error, {:policy_execution_failed, reason}}
  defp require_policy_success(_successful), do: :ok

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
