# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ExecutionLease do
  @moduledoc "Fenced, renewable ownership for native import execution and crash recovery."

  import Ecto.Query

  alias Backfill.Domains.Import
  alias Backfill.Platform.ConnectorSyncRetryPolicy
  alias Backfill.Repo
  alias Backfill.Resources.ImportJob
  alias Backfill.Workers.ImportWorker

  # The host caps the entire provider callback sequence at 120 seconds. Renew
  # between pages, with ample headroom for a callback and its persistence. Page
  # commits hold the same row lock as recovery and reject an expired owner.
  @duration_seconds 300

  def deadline, do: DateTime.add(DateTime.utc_now(), @duration_seconds, :second)

  def active?(job, now \\ DateTime.utc_now()) do
    expires_at =
      job.execution_expires_at ||
        DateTime.add(job.started_at || job.inserted_at, @duration_seconds, :second)

    job.status == :running and DateTime.compare(expires_at, now) == :gt
  end

  def current?(current, snapshot) do
    is_binary(snapshot.execution_token) and current.status == :running and
      current.execution_token == snapshot.execution_token and
      current.started_at == snapshot.started_at and current.config == snapshot.config and
      active?(current)
  end

  def authorize_recovery(job, opts) do
    case Keyword.fetch(opts, :recovery_for) do
      :error ->
        :ok

      {:ok, token} ->
        allowed_status =
          job.status == :running or
            (job.status == :failed and opts[:recovery_claimed] == true)

        if allowed_status and (job.execution_token || "legacy") == token,
          do: :ok,
          else: {:error, :stale_import_recovery}
    end
  end

  @doc "Transfers a recovery job to the execution it claimed, inside the claim transaction."
  def record_recovery_claim(job, opts) do
    if Keyword.has_key?(opts, :recovery_for) do
      transfer_recovery_job(job, opts)
    else
      :ok
    end
  end

  defp transfer_recovery_job(job, opts) do
    unless is_integer(opts[:recovery_job_id]), do: Repo.rollback(:invalid_import_recovery_job)

    queued =
      Repo.one(
        from(j in Oban.Job,
          where: j.id == ^opts[:recovery_job_id] and j.worker == "Backfill.Workers.ImportWorker",
          lock: "FOR UPDATE"
        )
      )

    with %Oban.Job{args: args} <- queued,
         true <- args["tenant_id"] == job.tenant_id and args["import_job_id"] == job.id,
         true <- args["recovery_for"] == opts[:recovery_for] do
      queued
      |> Ecto.Changeset.change(
        args:
          args
          |> Map.put("recovery_for", job.execution_token)
          |> Map.put("recovery_claimed", true)
      )
      |> Repo.update!()

      :ok
    else
      _stale -> Repo.rollback(:stale_import_recovery)
    end
  end

  def renew(%ImportJob{} = job) do
    Repo.transaction(fn ->
      Repo.put_tenant(job.tenant_id)
      Repo.advisory_xact_lock(job.tenant_id, "#{job.connector}:#{job.connection_id}")
      current = lock_job(job)

      if current && current?(current, job) do
        Import.renew_import_job_execution(current, tenant: job.tenant_id, authorize?: false)
      else
        {:error, :import_execution_lease_lost}
      end
    end)
    |> Repo.unwrap_transaction()
  end

  @doc "Requeues a bounded batch of abandoned imports without reclaiming active owners."
  def recover_expired(tenant_id) do
    now = DateTime.utc_now()
    legacy_cutoff = DateTime.add(now, -@duration_seconds, :second)

    jobs =
      Repo.with_tenant(tenant_id, fn ->
        Repo.all(
          from(j in ImportJob,
            where:
              j.tenant_id == ^tenant_id and j.status == :running and
                (j.execution_expires_at <= ^now or
                   (is_nil(j.execution_expires_at) and
                      fragment("COALESCE(?, ?)", j.started_at, j.inserted_at) <= ^legacy_cutoff)),
            order_by: [asc: j.started_at, asc: j.id],
            limit: 100
          )
        )
      end)

    Enum.each(jobs, &enqueue_recovery/1)
  end

  defp enqueue_recovery(job) do
    Repo.with_tenant(job.tenant_id, fn ->
      Repo.advisory_xact_lock(job.tenant_id, "#{job.connector}:#{job.connection_id}")

      case lock_job(job) do
        %ImportJob{status: :running} = current -> maybe_enqueue_recovery(current)
        _finished -> :ok
      end
    end)
  end

  defp maybe_enqueue_recovery(job) do
    unless active?(job) do
      # An executing Oban row may itself belong to a crashed node. Do not let it
      # suppress recovery: the persisted import lease, not queue state, admits
      # exactly one replacement. Available/scheduled retries remain deduplicated.
      %{
        import_job_id: job.id,
        tenant_id: job.tenant_id,
        recovery_for: job.execution_token || "legacy"
      }
      |> ImportWorker.new(
        max_attempts: job.max_retries || ConnectorSyncRetryPolicy.default_max_attempts(),
        meta: %{tenant_id: job.tenant_id},
        unique: [
          period: :infinity,
          fields: [:worker, :args],
          states: [:available, :scheduled, :retryable]
        ]
      )
      |> Oban.insert!()
    end
  end

  defp lock_job(job) do
    Repo.one(
      from(j in ImportJob,
        where: j.id == ^job.id and j.tenant_id == ^job.tenant_id,
        lock: "FOR UPDATE"
      )
    )
  end
end
