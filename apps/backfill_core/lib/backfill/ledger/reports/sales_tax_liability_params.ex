# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.SalesTaxLiabilityParams do
  @moduledoc """
  URL and date parameter handling for the Sales Tax Liability report.
  """

  alias Backfill.Ledger.Reports.ReportPeriod

  @sort_fields %{
    "agency" => :agency,
    "taxable_sales" => :taxable_sales,
    "tax_collected" => :tax_collected
  }

  @doc "Parse a URL sort field into a report sort atom."
  def sort_by(value), do: Map.get(@sort_fields, value, :jurisdiction)

  @doc "Parse a URL sort direction into a report sort direction atom."
  def sort_dir("desc"), do: :desc
  def sort_dir(_), do: :asc

  @doc "Resolve the effective date range for a report preset and URL params."
  def date_range(:custom, params, _today) do
    {parse_date(params["start"]), parse_date(params["end"])}
  end

  def date_range(preset, _params, today), do: ReportPeriod.date_range_for(preset, today)

  @doc "Build URL params from current report assigns plus event overrides."
  def build_url_params(assigns, overrides) do
    current_preset = ReportPeriod.preset_to_param(assigns.report_period_preset)
    preset = Map.get(overrides, :preset, current_preset)

    %{preset: preset}
    |> put_custom_dates(assigns, overrides)
    |> put_sort_params(assigns, overrides)
    |> reject_blank_values()
  end

  @doc "Convert a Date to a URL-safe string."
  def date_to_string(nil), do: nil
  def date_to_string(%Date{} = date), do: Date.to_iso8601(date)

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp put_custom_dates(params, %{start_date: start_date, end_date: end_date}, overrides) do
    if params.preset == "custom" do
      params
      |> put_present(:start, Map.get(overrides, :start, date_to_string(start_date)))
      |> put_present(:end, Map.get(overrides, :end, date_to_string(end_date)))
    else
      params
    end
  end

  defp put_sort_params(params, assigns, overrides) do
    sort_by = Map.get(overrides, :sort_by, Atom.to_string(assigns.sort_by))
    sort_dir = Map.get(overrides, :sort_dir, Atom.to_string(assigns.sort_dir))

    if sort_by != "jurisdiction" or sort_dir != "asc" do
      params
      |> Map.put(:sort_by, sort_by)
      |> Map.put(:sort_dir, sort_dir)
    else
      params
    end
  end

  defp put_present(params, _key, nil), do: params
  defp put_present(params, _key, ""), do: params
  defp put_present(params, key, value), do: Map.put(params, key, value)

  defp reject_blank_values(params) do
    params
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Map.new()
  end
end
