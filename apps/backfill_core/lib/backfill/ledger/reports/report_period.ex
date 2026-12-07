# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.ReportPeriod do
  @moduledoc """
  Date period calculations for financial reports.

  Provides preset date ranges (This Month, Last Month, etc.) for P&L reports
  and as-of dates for Balance Sheet reports.
  """

  @type preset ::
          :this_month
          | :last_month
          | :this_quarter
          | :last_quarter
          | :year_to_date
          | :this_year
          | :last_year
          | :custom

  @presets [
    :this_month,
    :last_month,
    :this_quarter,
    :last_quarter,
    :year_to_date,
    :this_year,
    :last_year,
    :custom
  ]

  @doc "Resolves a report range from the selected preset and optional custom URL dates."
  def range_from_params(:custom, params, _today),
    do: {parse_date(params["start"]), parse_date(params["end"])}

  def range_from_params(preset, _params, today), do: date_range_for(preset, today)

  def parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  def parse_date(nil), do: nil

  @doc "Returns the list of available presets."
  def presets, do: @presets

  @doc "Returns a human-readable label for a preset."
  def label(:this_month), do: "This Month"
  def label(:last_month), do: "Last Month"
  def label(:this_quarter), do: "This Quarter"
  def label(:last_quarter), do: "Last Quarter"
  def label(:year_to_date), do: "Year to Date"
  def label(:this_year), do: "This Year"
  def label(:last_year), do: "Last Year"
  def label(:custom), do: "Custom"

  @doc """
  Returns `{start_date, end_date}` for a P&L report period preset.
  """
  @spec date_range_for(preset(), Date.t()) :: {Date.t(), Date.t()}
  def date_range_for(:this_month, today) do
    start_date = Date.new!(today.year, today.month, 1)
    {start_date, today}
  end

  def date_range_for(:last_month, today) do
    first_of_this_month = Date.new!(today.year, today.month, 1)
    end_date = Date.add(first_of_this_month, -1)
    start_date = Date.new!(end_date.year, end_date.month, 1)
    {start_date, end_date}
  end

  def date_range_for(:this_quarter, today) do
    quarter = div(today.month - 1, 3)
    start_month = quarter * 3 + 1
    start_date = Date.new!(today.year, start_month, 1)
    {start_date, today}
  end

  def date_range_for(:last_quarter, today) do
    quarter = div(today.month - 1, 3)

    {start_month, year} =
      if quarter == 0, do: {10, today.year - 1}, else: {(quarter - 1) * 3 + 1, today.year}

    start_date = Date.new!(year, start_month, 1)
    end_date = Date.new!(year, start_month + 2, 1) |> Date.end_of_month()
    {start_date, end_date}
  end

  def date_range_for(:year_to_date, today) do
    start_date = Date.new!(today.year, 1, 1)
    {start_date, today}
  end

  def date_range_for(:this_year, today) do
    start_date = Date.new!(today.year, 1, 1)
    end_date = Date.new!(today.year, 12, 31)
    {start_date, end_date}
  end

  def date_range_for(:last_year, today) do
    start_date = Date.new!(today.year - 1, 1, 1)
    end_date = Date.new!(today.year - 1, 12, 31)
    {start_date, end_date}
  end

  @doc """
  Returns the as-of date for a Balance Sheet report preset.
  """
  @spec as_of_date_for(preset(), Date.t()) :: Date.t()
  def as_of_date_for(:this_month, today), do: today

  def as_of_date_for(:last_month, today) do
    first_of_this_month = Date.new!(today.year, today.month, 1)
    Date.add(first_of_this_month, -1)
  end

  def as_of_date_for(:this_quarter, today), do: today

  def as_of_date_for(:last_quarter, today) do
    quarter = div(today.month - 1, 3)
    {end_month, year} = if quarter == 0, do: {12, today.year - 1}, else: {quarter * 3, today.year}
    Date.new!(year, end_month, 1) |> Date.end_of_month()
  end

  def as_of_date_for(:year_to_date, today), do: today

  def as_of_date_for(:this_year, today) do
    Date.new!(today.year, 12, 31)
  end

  def as_of_date_for(:last_year, today) do
    Date.new!(today.year - 1, 12, 31)
  end

  @doc "Parses a preset string from URL params into an atom."
  def parse_preset("this_month"), do: :this_month
  def parse_preset("last_month"), do: :last_month
  def parse_preset("this_quarter"), do: :this_quarter
  def parse_preset("last_quarter"), do: :last_quarter
  def parse_preset("ytd"), do: :year_to_date
  def parse_preset("year_to_date"), do: :year_to_date
  def parse_preset("this_year"), do: :this_year
  def parse_preset("last_year"), do: :last_year
  def parse_preset("custom"), do: :custom
  def parse_preset(_), do: :this_month

  @doc "Converts a preset atom to a URL-safe string."
  def preset_to_param(:year_to_date), do: "ytd"
  def preset_to_param(preset) when is_atom(preset), do: Atom.to_string(preset)

  # Comparison helpers for period-over-period P&L

  @comparison_modes [:none, :prior_month, :prior_quarter, :prior_year]

  @doc "Returns the list of available comparison modes."
  def comparison_modes, do: @comparison_modes

  @doc "Returns a human-readable label for a comparison mode."
  def comparison_label(:none), do: "None"
  def comparison_label(:prior_month), do: "Prior Month"
  def comparison_label(:prior_quarter), do: "Prior Quarter"
  def comparison_label(:prior_year), do: "Same Period Last Year"

  @doc "Parses a comparison mode string from URL params into an atom."
  def parse_comparison("prior_month"), do: :prior_month
  def parse_comparison("prior_quarter"), do: :prior_quarter
  def parse_comparison("prior_year"), do: :prior_year
  def parse_comparison(_), do: :none

  @doc "Converts a comparison mode atom to a URL-safe string, or nil for :none."
  def comparison_to_param(:none), do: nil
  def comparison_to_param(mode), do: Atom.to_string(mode)

  @doc "Returns `{start_date, end_date}` for the comparison period."
  @spec comparison_range(:prior_month | :prior_quarter | :prior_year, Date.t(), Date.t()) ::
          {Date.t(), Date.t()}
  def comparison_range(:prior_month, start_date, end_date) do
    {Date.shift(start_date, month: -1), Date.shift(end_date, month: -1)}
  end

  def comparison_range(:prior_quarter, start_date, end_date) do
    {Date.shift(start_date, month: -3), Date.shift(end_date, month: -3)}
  end

  def comparison_range(:prior_year, start_date, end_date) do
    {Date.shift(start_date, year: -1), Date.shift(end_date, year: -1)}
  end
end
