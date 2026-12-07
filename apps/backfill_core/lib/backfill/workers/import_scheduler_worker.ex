# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ImportSchedulerWorker do
  @moduledoc "Claims due native import occurrences under their connection lock."
  use Oban.Worker, queue: :scheduler, max_attempts: 1, priority: 0, tags: ["scheduler"]

  import Ecto.Query
  require Logger

  alias Backfill.Connectors.{ExecutionLease, Imports}
  alias Backfill.Domains.Import
  alias Backfill.Platform.{ConnectorSyncConcurrencyPolicy, ConnectorSyncRetryPolicy}
  alias Backfill.Repo
  alias Backfill.Resources.{ImportJob, Tenant}
  alias Backfill.TenantContext
  alias Backfill.Workers.ImportWorker

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    tenant_ids =
      Repo.with_cross_tenant_lookup(fn -> Repo.all(from(t in Tenant, select: t.id)) end)

    Enum.each(tenant_ids, &schedule_tenant/1)
    :ok
  end

  defp schedule_tenant(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      ExecutionLease.recover_expired(tenant_id)

      Import.list_pending_scheduled_imports!(tenant: tenant_id, authorize?: false)
      |> Enum.each(&claim_due_job/1)
    end)
  end

  defp claim_due_job(job) do
    case claim_and_enqueue_import(job) do
      {:error, reason} ->
        Logger.warning("Native import schedule could not be claimed",
          import_job_id: job.id,
          reason: inspect(reason)
        )

      _result ->
        :ok
    end
  end

  @doc false
  def claim_and_enqueue_import(%ImportJob{} = job, scheduled_for \\ DateTime.utc_now()) do
    Repo.transaction(fn ->
      Repo.put_tenant(job.tenant_id)
      Repo.advisory_xact_lock(job.tenant_id, "#{job.connector}:#{job.connection_id}")

      claim_current(job, scheduled_for)
    end)
    |> Repo.unwrap_transaction()
  end

  defp claim_current(job, scheduled_for) do
    current =
      Repo.one(
        from(j in ImportJob,
          where: j.id == ^job.id and j.tenant_id == ^job.tenant_id,
          lock: "FOR UPDATE"
        )
      )

    case current do
      %ImportJob{status: :scheduled, next_run_at: %DateTime{} = next} ->
        if DateTime.compare(next, scheduled_for) in [:lt, :eq],
          do: claim(current, scheduled_for),
          else: :already_claimed

      _claimed_or_not_due ->
        :already_claimed
    end
  end

  defp claim(job, scheduled_for) do
    with {:ok, _connection} <- Imports.runnable(job),
         :ok <- ConnectorSyncConcurrencyPolicy.admit_scheduled_job(job) do
      current =
        job
        |> Ash.Changeset.for_update(:update, %{status: :pending, scheduled_for: scheduled_for},
          authorize?: false
        )
        |> Ash.update!(tenant: job.tenant_id, authorize?: false)

      case ImportWorker.new(%{import_job_id: current.id, tenant_id: current.tenant_id},
             max_attempts: current.max_retries || ConnectorSyncRetryPolicy.default_max_attempts(),
             meta: %{
               tenant_id: current.tenant_id,
               connector: current.connector,
               stream: current.stream
             }
           )
           |> Oban.insert() do
        {:ok, _oban_job} -> {:ok, current}
        {:error, reason} -> Repo.rollback(reason)
      end
    else
      {:blocked, gate} ->
        job
        |> Ash.Changeset.for_update(
          :update,
          %{next_run_at: DateTime.add(scheduled_for, gate.defer_seconds, :second)},
          authorize?: false
        )
        |> Ash.update!(tenant: job.tenant_id, authorize?: false)

        :deferred

      {:error, reason} ->
        Import.cancel_import_job!(job, tenant: job.tenant_id, authorize?: false)
        {:error, reason}
    end
  end
end
