# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ImportWorker do
  @moduledoc "Executes pinned native connector imports through the durable host."
  use Oban.Worker, queue: :imports, max_attempts: 3, priority: 2, tags: ["imports"]

  require Logger

  alias Backfill.ConnectionHealth
  alias Backfill.Connectors.{ExecutionLease, Imports}
  alias Backfill.Domains.Import

  alias Backfill.Platform.{
    CapabilityBroker,
    ConnectorSyncConcurrencyPolicy,
    ConnectorSyncRetryPolicy
  }

  alias Backfill.Resources.ImportJob
  alias Backfill.Workers.Helpers

  @impl Oban.Worker
  def backoff(job), do: ConnectorSyncRetryPolicy.backoff(job)

  @impl Oban.Worker
  def perform(
        %Oban.Job{args: %{"import_job_id" => id, "tenant_id" => tenant_id} = args} = oban_job
      ) do
    execution_opts =
      if Map.has_key?(args, "recovery_for") do
        [
          recovery_for: args["recovery_for"],
          recovery_claimed: args["recovery_claimed"] == true,
          recovery_job_id: oban_job.id
        ]
      else
        []
      end

    with :ok <- CapabilityBroker.authorize(:connector_read),
         {:ok, job} <- load_job(id, tenant_id),
         :ok <- ExecutionLease.authorize_recovery(job, execution_opts),
         {:ok, connection} <- admit_connection(job),
         {:ok, job} <- ConnectorSyncConcurrencyPolicy.start_import_job(job, execution_opts),
         {:ok, tenant} <- Helpers.get_tenant(tenant_id) do
      :telemetry.execute([:backfill, :import, :start], %{system_time: System.system_time()}, %{
        import_job_id: id,
        tenant_id: tenant_id,
        connector: job.connector,
        stream: job.stream
      })

      finish(Imports.run_import(job, tenant), connection)
    else
      {:blocked, gate} ->
        {:snooze, gate.defer_seconds}

      {:error, %CapabilityBroker.DeniedError{capability: capability}} ->
        {:cancel, {:capability_denied, capability}}

      {:error, :running} ->
        {:snooze, 60}

      {:error, reason} ->
        {:cancel, reason}
    end
  end

  defp load_job(id, tenant_id) do
    case Import.get_import_job(id, tenant: tenant_id, authorize?: false) do
      {:ok, %ImportJob{status: status} = job}
      when status in [:pending, :failed, :running] ->
        {:ok, job}

      {:ok, %ImportJob{status: status}} ->
        {:error, status}

      _missing ->
        {:error, :job_not_found}
    end
  end

  defp admit_connection(job) do
    case Imports.runnable(job) do
      {:ok, connection} ->
        {:ok, connection}

      {:error, reason} ->
        Import.cancel_import_job(job, tenant: job.tenant_id, authorize?: false)
        {:error, reason}
    end
  end

  defp finish({:ok, completed}, connection) do
    ConnectionHealth.record_success(connection, completed.tenant_id)

    :telemetry.execute(
      [:backfill, :import, :complete],
      %{items_imported: completed.items_imported, items_skipped: completed.items_skipped},
      %{
        import_job_id: completed.id,
        tenant_id: completed.tenant_id,
        connector: completed.connector,
        stream: completed.stream
      }
    )

    :ok
  end

  defp finish({:error, reason, failed}, connection) do
    message = Map.get(reason, :message, "Native import failed")
    ConnectionHealth.record_failure(connection, message, failed.tenant_id)
    notify_import_failed(failed, message)

    :telemetry.execute([:backfill, :import, :error], %{error_count: failed.error_count}, %{
      import_job_id: failed.id,
      tenant_id: failed.tenant_id,
      connector: failed.connector,
      stream: failed.stream
    })

    retry_after = ConnectorSyncRetryPolicy.retry_after_seconds(reason)

    cond do
      ConnectorSyncRetryPolicy.terminal?(reason, failed) ->
        {:cancel, reason}

      is_integer(retry_after) ->
        {:snooze, max(retry_after, ConnectorSyncRetryPolicy.backoff_seconds(failed.error_count))}

      true ->
        {:error, reason}
    end
  end

  defp finish({:error, reason}, _connection), do: {:error, reason}

  @doc "Records the start timestamp for an import phase."
  def record_phase_start(%ImportJob{} = job, phase) do
    field =
      case phase do
        :fetch -> :fetch_started_at
        :transform -> :transform_started_at
        :persist -> :persist_started_at
      end

    if Map.get(job, field) do
      job
    else
      now = DateTime.utc_now()

      job
      |> Ash.Changeset.for_update(:update, %{field => now})
      |> Ash.update!(tenant: job.tenant_id)
    end
  end

  @doc "Records the end timestamp for an import phase and emits phase telemetry."
  def record_phase_end(%ImportJob{} = job, phase) do
    {start_field, end_field} =
      case phase do
        :fetch -> {:fetch_started_at, :fetch_ended_at}
        :transform -> {:transform_started_at, :transform_ended_at}
        :persist -> {:persist_started_at, :persist_ended_at}
      end

    now = DateTime.utc_now()

    updated =
      job
      |> Ash.Changeset.for_update(:update, %{end_field => now})
      |> Ash.update!(tenant: job.tenant_id)

    start_at = Map.get(updated, start_field)

    if start_at do
      :telemetry.execute(
        [:backfill, :import, :phase],
        %{duration_ms: DateTime.diff(now, start_at, :millisecond)},
        %{
          phase: phase,
          import_job_id: updated.id,
          tenant_id: updated.tenant_id,
          connector: updated.connector,
          stream: updated.stream
        }
      )
    end

    updated
  end

  defp notify_import_failed(job, error_message) do
    Backfill.Notifications.notify!(job.tenant_id, %{
      type: :import_failed,
      title: "Import failed: #{job.connector}",
      body: "#{job.stream} import failed — #{error_message}",
      severity: :critical,
      link: "/imports",
      metadata: %{
        import_job_id: job.id,
        connector: job.connector,
        stream: job.stream,
        error_summary: error_message
      }
    })
  rescue
    e ->
      Logger.warning("Failed to send import failure notification: #{inspect(e)}",
        import_job_id: job.id
      )
  end
end
