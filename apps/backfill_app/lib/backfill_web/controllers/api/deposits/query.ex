# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Deposits.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.Deposit

  def build_index_query(params, %{limit: limit, offset: offset}) do
    Deposit
    |> maybe_filter_status(params["status"])
    |> maybe_filter_start_date(params["start_date"])
    |> maybe_filter_end_date(params["end_date"])
    |> sort(deposit_date: :desc, inserted_at: :desc)
    |> offset(offset)
    |> limit(limit)
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, ""), do: query

  defp maybe_filter_status(query, status) when status in ~w(pending deposited void) do
    filter(query, status == ^String.to_existing_atom(status))
  end

  defp maybe_filter_status(query, _status), do: query

  defp maybe_filter_start_date(query, nil), do: query
  defp maybe_filter_start_date(query, ""), do: query

  defp maybe_filter_start_date(query, start_date) do
    case Date.from_iso8601(start_date) do
      {:ok, date} -> filter(query, deposit_date >= ^date)
      _ -> query
    end
  end

  defp maybe_filter_end_date(query, nil), do: query
  defp maybe_filter_end_date(query, ""), do: query

  defp maybe_filter_end_date(query, end_date) do
    case Date.from_iso8601(end_date) do
      {:ok, date} -> filter(query, deposit_date <= ^date)
      _ -> query
    end
  end
end
