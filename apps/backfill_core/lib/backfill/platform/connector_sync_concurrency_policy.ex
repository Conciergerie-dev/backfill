# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSyncConcurrencyPolicy do
  @moduledoc """
  Default connection and stream concurrency contract for connector sync runs.
  """

  require Ash.Query
  import Ash.Expr
  import Ecto.Query, only: [from: 2]

  alias Backfill.Connectors.ExecutionLease
  alias Backfill.Domains.Import
  alias Backfill.Repo
  alias Backfill.Resources.ImportJob

  @default_max_connection_runs 1
  @default_max_stream_runs 1
  @default_defer_seconds 60
  @scheduler_active_statuses [:pending, :running, :paused]
  @worker_active_statuses [:running, :paused]

  def default_policy do
    %{
      "maxConnectionRuns" => @default_max_connection_runs,
      "maxStreamRuns" => @default_max_stream_runs,
      "deferSeconds" => @default_defer_seconds
    }
  end

  def connector_sync_job?(%ImportJob{config: config}) when is_map(config) do
    config["source"] == "native_connector"
  end

  def connector_sync_job?(_job), do: false

  def policy(%ImportJob{config: config}) when is_map(config) do
    configured_policy = config["concurrencyPolicy"] || config["concurrency_policy"] || %{}

    %{
      "maxConnectionRuns" =>
        positive_integer(
          configured_policy["maxConnectionRuns"] || configured_policy["max_connection_runs"],
          @default_max_connection_runs
        ),
      "maxStreamRuns" =>
        positive_integer(
          configured_policy["maxStreamRuns"] || configured_policy["max_stream_runs"],
          @default_max_stream_runs
        ),
      "deferSeconds" =>
        positive_integer(
          configured_policy["deferSeconds"] || configured_policy["defer_seconds"],
          @default_defer_seconds
        )
    }
  end

  def policy(_job), do: default_policy()

  def admit_scheduled_job(%ImportJob{} = job), do: admit(job, @scheduler_active_statuses)

  def start_import_job(%ImportJob{} = job, opts \\ []) do
    if connector_sync_job?(job) do
      start_connector_sync_job(job, opts)
    else
      {:error, :unsupported_import_source}
    end
  end

  defp start_connector_sync_job(job, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(job.tenant_id)
      start_connector_sync_job_in_transaction(job, opts)
    end)
    |> Repo.unwrap_transaction()
    |> notify_after_commit()
  end

  defp start_connector_sync_job_in_transaction(job, opts) do
    lock_connection(job)

    with {:ok, current} <- lock_current_import_job(job, opts),
         :ok <- admit(current, @worker_active_statuses),
         {:ok, {started, notifications}} <- start_import_job_with_notifications(current),
         :ok <- ExecutionLease.record_recovery_claim(started, opts) do
      {:ok, {started, notifications}}
    end
  end

  defp lock_current_import_job(job, opts) do
    current =
      Repo.one(
        from(current in ImportJob,
          where: current.id == ^job.id and current.tenant_id == ^job.tenant_id,
          lock: "FOR UPDATE"
        )
      )

    cond do
      is_nil(current) ->
        {:error, :job_not_found}

      current.status == :running and ExecutionLease.active?(current) ->
        {:error, :running}

      current.status not in [:pending, :failed, :running] ->
        {:error, current.status}

      true ->
        with :ok <- validate_job_authority(current, job),
             :ok <- ExecutionLease.authorize_recovery(current, opts) do
          {:ok, current}
        end
    end
  end

  defp validate_job_authority(current, snapshot) do
    if connector_sync_job?(current) and current.connector == snapshot.connector and
         current.connection_id == snapshot.connection_id do
      :ok
    else
      {:error, :import_job_authority_changed}
    end
  end

  defp start_import_job_with_notifications(job) do
    case Import.start_import_job(job,
           tenant: job.tenant_id,
           authorize?: false,
           return_notifications?: true
         ) do
      {:ok, started_job, notifications} -> {:ok, {started_job, notifications}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp notify_after_commit({:ok, {job, notifications}}) do
    Ash.Notifier.notify(notifications)
    {:ok, job}
  end

  defp notify_after_commit(result), do: result

  defp admit(%ImportJob{} = job, active_statuses) do
    if connector_sync_job?(job) do
      with {:ok, active_jobs} <- active_jobs(job, active_statuses) do
        evaluate(job, active_jobs)
      end
    else
      :ok
    end
  end

  defp active_jobs(job, active_statuses) do
    ImportJob
    |> Ash.Query.filter(
      expr(
        connector == ^job.connector and
          connection_id == ^job.connection_id and
          status in ^active_statuses
      )
    )
    |> Ash.Query.sort(started_at: :asc, scheduled_for: :asc, inserted_at: :asc)
    |> Ash.read(tenant: job.tenant_id, authorize?: false)
  end

  defp evaluate(%ImportJob{} = job, active_jobs) do
    active_jobs = Enum.reject(active_jobs, &(&1.id == job.id))
    same_stream_jobs = Enum.filter(active_jobs, &(&1.stream == job.stream))
    policy = policy(job)

    cond do
      at_limit?(same_stream_jobs, policy["maxStreamRuns"]) ->
        {:blocked, gate(:stream, List.first(same_stream_jobs), policy)}

      at_limit?(active_jobs, policy["maxConnectionRuns"]) ->
        {:blocked, gate(:connection, List.first(active_jobs), policy)}

      true ->
        :ok
    end
  end

  defp gate(scope, active_job, policy) do
    %{
      scope: scope,
      active_import_job_id: active_job.id,
      active_stream: active_job.stream,
      policy: policy,
      defer_seconds: policy["deferSeconds"]
    }
  end

  defp positive_integer(value, _default) when is_integer(value) and value > 0, do: value

  defp positive_integer(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> parsed
      _parse_error -> default
    end
  end

  defp positive_integer(_value, default), do: default

  defp at_limit?(jobs, limit), do: not is_nil(Enum.at(jobs, limit - 1))

  defp lock_connection(%ImportJob{} = job) do
    Repo.advisory_xact_lock(job.tenant_id, "#{job.connector}:#{job.connection_id}")
  end
end
