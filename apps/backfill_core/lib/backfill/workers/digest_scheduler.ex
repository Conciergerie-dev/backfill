# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.DigestScheduler do
  @moduledoc """
  Hourly scheduler for tenant notification digest jobs.
  """
  use Oban.Worker,
    queue: :email,
    max_attempts: 1,
    tags: ["email", "digest_scheduler"]

  require Ash.Query
  require Logger

  alias Backfill.NotificationDigests
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Timezones
  alias Backfill.Workers.DigestWorker

  @send_hour 7

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: enqueue_due_digests(DateTime.utc_now())

  @doc "Enqueues the digest windows due at a given UTC scheduling instant."
  def enqueue_due_digests(%DateTime{} = now) do
    Repo.with_cross_tenant_lookup(fn ->
      Tenant
      |> Ash.Query.for_read(:read, %{}, authorize?: false)
      |> Ash.read!()
    end)
    |> Enum.each(&enqueue_due_digest_jobs(&1, now))

    :ok
  end

  defp enqueue_due_digest_jobs(tenant, now) do
    tenant
    |> due_digest_jobs(now)
    |> Enum.each(&enqueue_digest_job(tenant, &1))
  end

  defp enqueue_digest_job(tenant, %{kind: kind, period_start: period_start}) do
    case DigestWorker.enqueue(tenant.id, kind, period_start) do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.error("Failed to enqueue digest",
          tenant_id: tenant.id,
          digest_kind: kind,
          period_start: period_start,
          reason: inspect(reason)
        )
    end
  end

  def due_digest_jobs(%Tenant{} = tenant, %DateTime{} = now) do
    with {:ok, local_now} <- shift_to_tenant_timezone(now, NotificationDigests.timezone(tenant)),
         true <- local_now.hour == @send_hour do
      local_date = DateTime.to_date(local_now)

      [
        maybe_due_digest(tenant, :daily, local_date),
        maybe_due_weekly_digest(tenant, local_date)
      ]
      |> Enum.reject(&is_nil/1)
    else
      _ -> []
    end
  end

  defp maybe_due_digest(tenant, kind, local_date) do
    if NotificationDigests.enabled?(tenant, kind) do
      %{kind: kind, period_start: NotificationDigests.period_start_for(kind, local_date)}
    end
  end

  defp maybe_due_weekly_digest(tenant, local_date) do
    if Date.day_of_week(local_date) == 1 do
      maybe_due_digest(tenant, :weekly, local_date)
    end
  end

  defp shift_to_tenant_timezone(now, timezone) do
    case Timezones.shift_utc(now, timezone) do
      {:ok, local_now} ->
        {:ok, local_now}

      {:error, _reason} ->
        Timezones.shift_utc(now, NotificationDigests.default_timezone())
    end
  end
end
