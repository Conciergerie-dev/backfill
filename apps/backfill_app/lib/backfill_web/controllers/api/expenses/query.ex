# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Expenses.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Finance.StatusFilters
  alias Backfill.Resources.Finance.Expense

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      Expense
      |> apply_date_from_filter(params["start_date"])
      |> apply_date_to_filter(params["end_date"])
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)

    case StatusFilters.expense(base, params["status"]) do
      {:ok, query} -> {:ok, query}
      {:error, message} -> {:error, {:invalid_payload, %{"status" => message}}}
    end
  end

  def load_relationships(query) do
    load(query, [:document_lines, :payment_account])
  end

  defp apply_date_from_filter(query, nil), do: query
  defp apply_date_from_filter(query, ""), do: query

  defp apply_date_from_filter(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} -> filter(query, document_date >= ^date)
      _ -> query
    end
  end

  defp apply_date_to_filter(query, nil), do: query
  defp apply_date_to_filter(query, ""), do: query

  defp apply_date_to_filter(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} -> filter(query, document_date <= ^date)
      _ -> query
    end
  end
end
