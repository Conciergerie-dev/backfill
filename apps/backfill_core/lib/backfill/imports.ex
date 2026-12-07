# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Imports do
  @moduledoc """
  Internal persistence and lifecycle helpers for import jobs.

  Connector callers use `Backfill.Connectors.Imports.enqueue/4` for manual
  imports and `Backfill.Connectors.Schedules.reconcile/2` for schedules.
  Those host entry points validate the registered package, persisted connection
  and stream, then pin the job to that authority before using these helpers.

  Creating an ImportJob directly does not establish connector support. The worker
  rejects jobs without current native connection and package identity. Mercury's
  import date filter is saved through `Backfill.Connectors.Connections`;
  this module does not expose a separate supported historical-import workflow.
  """

  alias Ash.Query
  alias Backfill.Documents.ListFilters
  alias Backfill.Domains.Import, as: ImportDomain
  alias Backfill.Platform.ConnectorSyncRetryPolicy
  alias Backfill.Resources.ImportJob
  alias Backfill.Workers.ImportWorker
  alias Crontab.CronExpression.Parser, as: CronParser
  alias Crontab.Scheduler, as: CronScheduler

  @doc "Filters import jobs by UTC calendar day, including the entire end date."
  def history_query(tenant_id, actor, filters, sort) do
    query =
      ImportJob
      |> Query.for_read(:read, %{}, tenant: tenant_id, actor: actor)
      |> ListFilters.filter_status(filters.status_filter)
      |> ListFilters.equal(:connector, filters.connector_filter)
      |> ListFilters.equal(:connection_id, filters.connection_filter)
      |> ListFilters.equal(:stream, filters.stream_filter)
      |> Query.sort([sort])

    query
    |> date_bound(filters.date_from, :gte)
    |> date_bound(filters.date_to, :lt)
  end

  defp date_bound(query, value, op) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        date = if op == :lt, do: Date.add(date, 1), else: date
        Query.do_filter(query, inserted_at: [{op, DateTime.new!(date, ~T[00:00:00], "Etc/UTC")}])

      {:error, _} ->
        query
    end
  end

  defp date_bound(query, _, _), do: query

  @doc """
  Persists a manual import job for a host caller with pinned native configuration.

  ## Options

  - `:start` - If true, immediately enqueue the import worker (default: true)
  - `:batch_size` - Number of items to fetch per page (default: 100)
  - `:config` - Host-pinned connection, stream and package authority

  """
  def create_manual_import(tenant_id, connector, connection_id, stream, opts \\ []) do
    start_immediately = Keyword.get(opts, :start, true)
    batch_size = Keyword.get(opts, :batch_size, 100)
    config = Keyword.get(opts, :config, %{})
    config_snapshot = build_config_snapshot(connector, connection_id, stream, :manual, opts)

    attrs = %{
      connector: connector,
      connection_id: connection_id,
      stream: stream,
      job_type: :manual,
      batch_size: batch_size,
      config: config,
      config_snapshot: config_snapshot
    }

    with {:ok, job} <- ImportDomain.create_import_job(attrs, ash_opts(tenant_id, opts)) do
      maybe_start_created_import(job, start_immediately)
    end
  end

  @doc """
  Persists an internal job record with an explicit date interval.

  This record helper does not grant a connector historical-import capabilities;
  supported connector entry points must provide pinned native configuration.

  ## Options

  - `:start_date` - Start of date range (required)
  - `:end_date` - End of date range (optional, defaults to now)
  - `:start` - If true, immediately enqueue the import worker (default: true)
  - `:batch_size` - Number of items to fetch per page (default: 100)

  """
  def create_historical_import(tenant_id, connector, connection_id, stream, opts) do
    start_date = Keyword.fetch!(opts, :start_date)
    end_date = Keyword.get(opts, :end_date)
    start_immediately = Keyword.get(opts, :start, true)
    batch_size = Keyword.get(opts, :batch_size, 100)
    config = Keyword.get(opts, :config, %{})
    config_snapshot = build_config_snapshot(connector, connection_id, stream, :historical, opts)

    attrs = %{
      connector: connector,
      connection_id: connection_id,
      stream: stream,
      job_type: :historical,
      start_date: start_date,
      end_date: end_date,
      batch_size: batch_size,
      config: config,
      config_snapshot: config_snapshot
    }

    with {:ok, job} <- ImportDomain.create_import_job(attrs, ash_opts(tenant_id, opts)) do
      maybe_start_created_import(job, start_immediately)
    end
  end

  @doc """
  Persists one scheduled occurrence for the native schedule host.

  ## Options

  - `:schedule` - Cron expression (required, e.g., "0 * * * *" for hourly)
  - `:batch_size` - Number of items to fetch per page (default: 100)

  - `:config` - Host-pinned connection, stream and package authority
  """
  def create_scheduled_import(tenant_id, connector, connection_id, stream, opts) do
    schedule = Keyword.fetch!(opts, :schedule)
    batch_size = Keyword.get(opts, :batch_size, 100)
    config = Keyword.get(opts, :config, %{})
    max_retries = Keyword.get(opts, :max_retries, ConnectorSyncRetryPolicy.default_max_attempts())
    config_snapshot = build_config_snapshot(connector, connection_id, stream, :scheduled, opts)

    # Parse cron and calculate next run time
    with {:ok, cron} <- CronParser.parse(schedule),
         {:ok, next_naive} <-
           CronScheduler.get_next_run_date(cron, DateTime.utc_now() |> DateTime.to_naive()) do
      next_run = DateTime.from_naive!(next_naive, "Etc/UTC")

      ash_opts = ash_opts(tenant_id, opts)

      ImportDomain.create_import_job(
        %{
          connector: connector,
          connection_id: connection_id,
          stream: stream,
          job_type: :scheduled,
          status: :scheduled,
          schedule: schedule,
          batch_size: batch_size,
          config: config,
          config_snapshot: config_snapshot,
          max_retries: max_retries,
          scheduled_for: next_run
        },
        ash_opts
      )
      |> case do
        {:ok, job} ->
          job
          |> Ash.Changeset.for_update(:update, %{next_run_at: next_run})
          |> Ash.update(ash_opts)

        error ->
          error
      end
    end
  end

  defp build_config_snapshot(connector, connection_id, stream, job_type, opts) do
    %{
      "connector" => connector,
      "connection_id" => connection_id,
      "stream" => stream,
      "job_type" => job_type,
      "batch_size" => Keyword.get(opts, :batch_size, 100),
      "max_retries" => Keyword.get(opts, :max_retries),
      "start_date" => Keyword.get(opts, :start_date),
      "end_date" => Keyword.get(opts, :end_date),
      "schedule" => Keyword.get(opts, :schedule),
      "config" => Keyword.get(opts, :config, %{}),
      "requested_at" => DateTime.utc_now()
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp ash_opts(tenant_id, opts) do
    actor = Keyword.get(opts, :actor)

    [tenant: tenant_id]
    |> then(fn ash_opts -> if actor, do: Keyword.put(ash_opts, :actor, actor), else: ash_opts end)
    |> Keyword.put(:authorize?, Keyword.get(opts, :authorize?, not is_nil(actor)))
  end

  @doc """
  Starts an import job by enqueuing the ImportWorker.

  ## Examples

      {:ok, oban_job} = Imports.start_import(job)
  """
  def start_import(%ImportJob{} = job) do
    ImportWorker.new(%{import_job_id: job.id, tenant_id: job.tenant_id},
      max_attempts: job.max_retries || ConnectorSyncRetryPolicy.default_max_attempts(),
      meta: %{tenant_id: job.tenant_id, connector: job.connector, stream: job.stream}
    )
    |> Oban.insert()
  end

  def start_import(job_id, tenant_id) when is_binary(job_id) do
    with {:ok, job} <- get_import(job_id, tenant_id) do
      start_import(job)
    end
  end

  @doc """
  Pauses a running import job.

  Lifecycle controls require an actor with write permission. Trusted internal
  callers must explicitly pass `authorize?: false`.

  The import will stop after completing the current batch. It can be resumed
  from where it left off.

  ## Examples

      {:ok, job} = Imports.pause_import(job_id, tenant_id, actor: actor)
  """
  def pause_import(job_id, tenant_id, opts \\ []) do
    opts = Keyword.put_new(opts, :authorize?, true)

    with {:ok, job} <- get_import(job_id, tenant_id, opts) do
      ImportDomain.pause_import_job(job, ash_opts(tenant_id, opts))
    end
  end

  @doc """
  Resumes a paused import job.

  The import will continue from where it left off using the stored cursor.

  ## Examples

      {:ok, oban_job} = Imports.resume_import(job_id, tenant_id, actor: actor)
  """
  def resume_import(job_id, tenant_id, opts \\ []) do
    opts = Keyword.put_new(opts, :authorize?, true)

    with {:ok, job} <- get_import(job_id, tenant_id, opts),
         true <- job.status == :paused || {:error, :not_paused},
         {:ok, resumed_job} <- ImportDomain.resume_import_job(job, ash_opts(tenant_id, opts)) do
      start_import(resumed_job)
    end
  end

  @doc """
  Cancels an import job.

  A cancelled job cannot be resumed.

  ## Examples

      {:ok, job} = Imports.cancel_import(job_id, tenant_id, actor: actor)
  """
  def cancel_import(job_id, tenant_id, opts \\ []) do
    opts = Keyword.put_new(opts, :authorize?, true)

    with {:ok, job} <- get_import(job_id, tenant_id, opts) do
      ImportDomain.cancel_import_job(job, ash_opts(tenant_id, opts))
    end
  end

  defp maybe_start_created_import(job, true) do
    case start_import(job) do
      {:ok, oban_job} -> {:ok, job, oban_job}
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_start_created_import(job, false), do: {:ok, job, nil}

  @doc """
  Gets an import job by ID.

  ## Examples

      {:ok, job} = Imports.get_import(job_id, tenant_id)
  """
  def get_import(job_id, tenant_id, opts \\ []) do
    case Ash.get(ImportJob, job_id, ash_opts(tenant_id, opts)) do
      {:ok, nil} -> {:error, :not_found}
      {:ok, job} -> {:ok, job}
      {:error, _} -> {:error, :not_found}
    end
  end

  @doc """
  Lists import jobs for a connection.

  ## Examples

      jobs = Imports.list_imports_for_connection(tenant_id, "mercury", "primary")
  """
  def list_imports_for_connection(tenant_id, connector, connection_id) do
    ImportDomain.list_imports_by_connection(connector, connection_id, tenant: tenant_id)
  end

  @doc """
  Gets the sync cursor for a stream.

  Returns `nil` if no cursor exists.

  ## Examples

      cursor = Imports.get_cursor(tenant_id, "mercury", "primary", "bank_transactions")
  """
  def get_cursor(tenant_id, connector, connection_id, stream) do
    case ImportDomain.get_sync_cursor(connector, connection_id, stream, tenant: tenant_id) do
      {:ok, [cursor | _]} -> cursor
      _ -> nil
    end
  end

  @doc """
  Resets the sync cursor for a stream.

  This will cause the next import to start from the beginning.

  ## Examples

      {:ok, cursor} = Imports.reset_cursor(tenant_id, "mercury", "primary", "bank_transactions")
  """
  def reset_cursor(tenant_id, connector, connection_id, stream) do
    case get_cursor(tenant_id, connector, connection_id, stream) do
      nil ->
        {:ok, nil}

      cursor ->
        ImportDomain.reset_sync_cursor(cursor, tenant: tenant_id)
    end
  end
end
