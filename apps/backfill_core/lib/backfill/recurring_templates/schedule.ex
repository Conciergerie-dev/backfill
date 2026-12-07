# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.RecurringTemplates.Schedule do
  @moduledoc """
  Shared UTC cron calculation for recurring-template lifecycle paths.

  Authenticated Invoice and retained VendorBill workers use the same catch-up
  bound so schedule advancement cannot drift across releases.
  """

  alias Crontab.CronExpression.Parser, as: CronParser
  alias Crontab.Scheduler, as: CronScheduler

  @max_catch_up_attempts 500

  @doc "Returns the first cron occurrence after the supplied UTC timestamp."
  @spec next_run(String.t(), DateTime.t()) :: DateTime.t() | nil
  def next_run(schedule, %DateTime{} = from) when is_binary(schedule) do
    naive_from = DateTime.to_naive(from)

    with {:ok, cron} <- CronParser.parse(schedule),
         {:ok, next_naive} <- CronScheduler.get_next_run_date(cron, naive_from) do
      DateTime.from_naive!(next_naive, "Etc/UTC")
    else
      _invalid -> nil
    end
  end

  @doc "Returns the first bounded cron occurrence strictly after `now`."
  @spec next_future_run(String.t(), DateTime.t(), DateTime.t()) :: DateTime.t() | nil
  def next_future_run(schedule, %DateTime{} = from, %DateTime{} = now)
      when is_binary(schedule) do
    next_future_run(schedule, from, now, 0)
  end

  defp next_future_run(_schedule, _from, _now, attempts)
       when attempts >= @max_catch_up_attempts,
       do: nil

  defp next_future_run(schedule, from, now, attempts) do
    case next_run(schedule, from) do
      nil ->
        nil

      next_run ->
        if DateTime.compare(next_run, now) == :gt do
          next_run
        else
          next_future_run(
            schedule,
            DateTime.add(next_run, 1, :second),
            now,
            attempts + 1
          )
        end
    end
  end
end
