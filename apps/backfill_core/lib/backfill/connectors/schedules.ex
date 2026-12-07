# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Schedules do
  @moduledoc """
  Reconciles native poll schedules with persisted connection authority.

  Each occurrence keeps its own import job and page evidence. Completion creates
  the next occurrence; it never overwrites a previous run's progress or errors.
  Changes cancel work pinned to superseded settings before creating new work.
  Retryable failures retain their occurrence while an Oban attempt remains active.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Checks.HasPermission
  alias Backfill.Connectors.{Imports, Registry}
  alias Backfill.Domains.Import
  alias Backfill.Imports, as: ImportJobs
  alias Backfill.Repo
  alias Backfill.Resources.{ImportJob, TenantConnection}
  alias Crontab.CronExpression.Parser
  alias Crontab.Scheduler

  @active [:scheduled, :pending, :running, :paused, :failed]
  @oban_active ["available", "scheduled", "executing", "retryable"]
  @frequencies %{
    "hourly" => "0 * * * *",
    "daily" => "0 2 * * *",
    "weekly" => "0 2 * * 1",
    "monthly" => "0 2 1 * *",
    "realtime" => ""
  }

  @doc "Returns the stored cron schedule, including migrated frequency settings."
  def stream_schedule(definition, settings) do
    Map.get(
      settings,
      "schedule",
      Map.get(@frequencies, settings["frequency"], definition.schedule)
    )
  end

  def reconcile(%TenantConnection{} = connection, opts \\ []) do
    transact(connection, opts, fn current, jobs, ash_opts ->
      reconcile_current(current, jobs, ash_opts, opts)
    end)
  end

  defp reconcile_current(%{enabled: false}, jobs, ash_opts, _opts),
    do: cancel_jobs(jobs, ash_opts)

  defp reconcile_current(connection, jobs, ash_opts, opts) do
    with {:ok, registrations} <- Registry.configured(),
         {:ok, registration} <- Registry.fetch(registrations, connection.connector),
         :ok <- Registry.validate_settings(registration, connection.config["settings"] || %{}) do
      reconcile_streams(connection, registration, jobs, ash_opts, opts)
    end
  end

  def cancel(%TenantConnection{} = connection, opts \\ []) do
    transact(connection, opts, fn _current, jobs, ash_opts -> cancel_jobs(jobs, ash_opts) end)
  end

  defp transact(connection, opts, operation) do
    allowed? =
      not Keyword.has_key?(opts, :actor) or
        (HasPermission.match?(opts[:actor], nil, permission: "connectors:write") and
           match?(%Actor{tenant: %{id: id}} when id == connection.tenant_id, opts[:actor]))

    ash_opts =
      if Keyword.has_key?(opts, :actor),
        do: [tenant: connection.tenant_id, actor: opts[:actor]],
        else: [tenant: connection.tenant_id, authorize?: false]

    if allowed?,
      do: locked_transaction(connection, ash_opts, operation),
      else: {:error, :forbidden}
  end

  defp locked_transaction(connection, ash_opts, operation) do
    Repo.transaction(fn ->
      Repo.put_tenant(connection.tenant_id)

      Repo.advisory_xact_lock(
        connection.tenant_id,
        "#{connection.connector}:#{connection.connection_id}"
      )

      current =
        TenantConnection
        |> where([c], c.id == ^connection.id and c.tenant_id == ^connection.tenant_id)
        |> lock("FOR UPDATE")
        |> Repo.one!()

      jobs = active_jobs(current)

      case operation.(current, jobs, ash_opts) do
        {:ok, count} -> count
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp active_jobs(connection) do
    jobs =
      ImportJob
      |> where(
        [j],
        j.tenant_id == ^connection.tenant_id and j.connector == ^connection.connector and
          j.connection_id == ^connection.connection_id and j.status in ^@active
      )
      |> order_by([j], asc: j.inserted_at, asc: j.id)
      |> lock("FOR UPDATE")
      |> Repo.all()

    retry_ids =
      Oban.Job
      |> where(
        [j],
        j.state in ^@oban_active and j.worker == "Backfill.Workers.ImportWorker" and
          fragment("?->>'tenant_id' = ?", j.args, ^connection.tenant_id)
      )
      |> select([j], fragment("?->>'import_job_id'", j.args))
      |> Repo.all()
      |> MapSet.new()

    Enum.filter(jobs, &(&1.status != :failed or MapSet.member?(retry_ids, &1.id)))
  end

  defp reconcile_streams(connection, registration, jobs, ash_opts, opts) do
    keys = Enum.map(registration.descriptor.streams, & &1.key)
    retired = Enum.reject(jobs, &(&1.stream in keys))

    with {:ok, _} <- cancel_jobs(retired, ash_opts) do
      reconcile_definitions(connection, registration, jobs, ash_opts, opts)
    end
  end

  defp reconcile_definitions(connection, registration, jobs, ash_opts, opts) do
    Enum.reduce_while(registration.descriptor.streams, {:ok, 0}, fn definition, {:ok, count} ->
      existing = Enum.filter(jobs, &(&1.stream == definition.key))

      case reconcile_stream(connection, registration, definition, existing, ash_opts, opts) do
        {:ok, created} -> {:cont, {:ok, count + created}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp reconcile_stream(connection, registration, definition, jobs, ash_opts, opts) do
    settings = Map.get(connection.sync_settings, definition.key, %{})
    enabled? = Map.get(settings, "enabled", definition.default_enabled?)

    schedule = stream_schedule(definition, settings)

    config = Imports.config_for(connection, registration, definition)

    cond do
      enabled? == false ->
        cancel_jobs(jobs, ash_opts)

      enabled? != true ->
        {:error, :invalid_stream_enabled}

      schedule in [nil, ""] ->
        jobs
        |> Enum.filter(&(&1.job_type == :scheduled or &1.config != config))
        |> cancel_jobs(ash_opts)

      is_binary(schedule) ->
        plan = %{
          connection: connection,
          definition: definition,
          config: config,
          schedule: schedule,
          ash_opts: ash_opts,
          opts: opts
        }

        reconcile_occurrence(plan, jobs)

      true ->
        {:error, :invalid_schedule}
    end
  end

  defp reconcile_occurrence(plan, jobs) do
    with {:ok, cron} <- Parser.parse(plan.schedule),
         {:ok, next} <-
           Scheduler.get_next_run_date(cron, DateTime.utc_now() |> DateTime.to_naive()) do
      {keep, stale} =
        Enum.split_with(
          jobs,
          &((&1.status == :scheduled and &1.job_type == :scheduled) or &1.config == plan.config)
        )

      scheduled =
        keep
        |> Enum.filter(&(&1.job_type == :scheduled))
        |> Enum.sort_by(&(&1.status == :scheduled))

      [current | duplicates] = scheduled ++ [nil]

      with {:ok, _} <- cancel_jobs(stale ++ Enum.reject(duplicates, &is_nil/1), plan.ash_opts) do
        keep_or_create(current, Map.put(plan, :next, DateTime.from_naive!(next, "Etc/UTC")))
      end
    end
  end

  defp keep_or_create(nil, plan) do
    connection = plan.connection

    case ImportJobs.create_scheduled_import(
           connection.tenant_id,
           connection.connector,
           connection.connection_id,
           plan.definition.key,
           Keyword.merge(plan.opts, schedule: plan.schedule, config: plan.config)
         ) do
      {:ok, _job} -> {:ok, 1}
      {:error, _reason} = error -> error
    end
  end

  defp keep_or_create(%{status: :scheduled} = job, plan) do
    attrs = %{config: plan.config, schedule: plan.schedule}

    attrs =
      if job.schedule == plan.schedule,
        do: attrs,
        else: Map.merge(attrs, %{next_run_at: plan.next, scheduled_for: plan.next})

    if job.config == plan.config and job.schedule == plan.schedule do
      {:ok, 0}
    else
      case Import.configure_import_schedule(job, attrs, plan.ash_opts) do
        {:ok, _job} -> {:ok, 0}
        {:error, _reason} = error -> error
      end
    end
  end

  defp keep_or_create(_job, _plan), do: {:ok, 0}

  defp cancel_jobs(jobs, ash_opts) do
    Enum.reduce_while(jobs, {:ok, 0}, fn job, {:ok, count} ->
      case Import.cancel_import_job(job, ash_opts) do
        {:ok, _job} -> {:cont, {:ok, count}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end
end
