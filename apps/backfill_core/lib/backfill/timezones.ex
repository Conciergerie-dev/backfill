# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Timezones do
  @moduledoc """
  Timezone calculations for tenant-facing digest scheduling.

  The tenant settings UI currently exposes UTC and a fixed set of US timezones.
  This module keeps digest scheduling and digest windows consistent for those
  zones without pulling in a runtime timezone-data dependency.
  """

  @zones %{
    "UTC" => %{std_offset: 0, dst?: false, abbr: "UTC"},
    "Etc/UTC" => %{std_offset: 0, dst?: false, abbr: "UTC"},
    "America/New_York" => %{std_offset: -5, dst_abbr: "EDT", std_abbr: "EST"},
    "America/Chicago" => %{std_offset: -6, dst_abbr: "CDT", std_abbr: "CST"},
    "America/Denver" => %{std_offset: -7, dst_abbr: "MDT", std_abbr: "MST"},
    "America/Los_Angeles" => %{std_offset: -8, dst_abbr: "PDT", std_abbr: "PST"},
    "America/Anchorage" => %{std_offset: -9, dst_abbr: "AKDT", std_abbr: "AKST"},
    "America/Phoenix" => %{std_offset: -7, dst?: false, abbr: "MST"},
    "Pacific/Honolulu" => %{std_offset: -10, dst?: false, abbr: "HST"}
  }

  @type timezone :: String.t()

  @spec shift_utc(DateTime.t(), timezone()) :: {:ok, DateTime.t()} | {:error, :unknown_timezone}
  def shift_utc(%DateTime{} = datetime, timezone) when is_binary(timezone) do
    with {:ok, zone} <- zone(timezone) do
      utc = DateTime.shift_zone!(datetime, "Etc/UTC")
      dst? = dst_for_utc?(zone, utc)
      {:ok, build_local_datetime(utc, timezone, zone, dst?)}
    end
  end

  @spec local_midnight_to_utc(Date.t(), timezone()) ::
          {:ok, DateTime.t()} | {:error, :unknown_timezone}
  def local_midnight_to_utc(%Date{} = date, timezone) when is_binary(timezone) do
    with {:ok, zone} <- zone(timezone) do
      dst? = dst_for_local_midnight?(zone, date)
      total_offset = total_offset_seconds(zone, dst?)

      utc_midnight =
        date
        |> DateTime.new!(~T[00:00:00], "Etc/UTC")
        |> DateTime.add(-total_offset, :second)

      {:ok, utc_midnight}
    end
  end

  defp zone(timezone) do
    case Map.fetch(@zones, timezone) do
      {:ok, zone} -> {:ok, zone}
      :error -> {:error, :unknown_timezone}
    end
  end

  defp build_local_datetime(utc, timezone, zone, dst?) do
    total_offset = total_offset_seconds(zone, dst?)
    local = utc |> DateTime.to_naive() |> NaiveDateTime.add(total_offset, :second)
    {date, time} = NaiveDateTime.to_erl(local)
    {year, month, day} = date
    {hour, minute, second} = time

    %DateTime{
      calendar: Calendar.ISO,
      year: year,
      month: month,
      day: day,
      hour: hour,
      minute: minute,
      second: second,
      microsecond: local.microsecond,
      std_offset: if(dst?, do: 3600, else: 0),
      utc_offset: zone.std_offset * 3600,
      zone_abbr: zone_abbr(zone, dst?),
      time_zone: timezone
    }
  end

  defp total_offset_seconds(zone, dst?) do
    zone.std_offset * 3600 + if(dst?, do: 3600, else: 0)
  end

  defp zone_abbr(%{abbr: abbr}, _dst?), do: abbr
  defp zone_abbr(%{dst_abbr: abbr}, true), do: abbr
  defp zone_abbr(%{std_abbr: abbr}, false), do: abbr

  defp dst_for_utc?(%{dst?: false}, _utc), do: false

  defp dst_for_utc?(%{std_offset: std_offset}, utc) do
    year = utc.year
    starts_at = us_dst_start_date(year) |> utc_transition_at(2, std_offset)
    ends_at = us_dst_end_date(year) |> utc_transition_at(2, std_offset + 1)

    DateTime.compare(utc, starts_at) != :lt and DateTime.compare(utc, ends_at) == :lt
  end

  defp dst_for_local_midnight?(%{dst?: false}, _date), do: false

  defp dst_for_local_midnight?(_zone, date) do
    year = date.year

    Date.compare(date, us_dst_start_date(year)) == :gt and
      Date.compare(date, us_dst_end_date(year)) != :gt
  end

  defp utc_transition_at(date, local_hour, offset_hours) do
    date
    |> DateTime.new!(Time.new!(local_hour, 0, 0), "Etc/UTC")
    |> DateTime.add(-offset_hours * 3600, :second)
  end

  defp us_dst_start_date(year), do: nth_weekday(year, 3, 7, 2)
  defp us_dst_end_date(year), do: nth_weekday(year, 11, 7, 1)

  defp nth_weekday(year, month, weekday, nth) do
    first = Date.new!(year, month, 1)
    offset = rem(weekday - Date.day_of_week(first) + 7, 7)
    Date.add(first, offset + 7 * (nth - 1))
  end
end
