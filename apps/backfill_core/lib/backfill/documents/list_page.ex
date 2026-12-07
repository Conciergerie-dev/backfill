# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.ListPage do
  @moduledoc "Read one page and count the records matching the same tenant-scoped query."

  alias Ash.Query

  @doc "Apply a list or export sort using its public column names and default field."
  def sort(query, {column, direction}, fields, default) do
    Query.sort(query, [{Map.get(fields, column, default), direction}])
  end

  def group_by_month(records, date) do
    Enum.group_by(records, fn record ->
      case date.(record) do
        nil -> "No Date"
        value -> Calendar.strftime(value, "%B %Y")
      end
    end)
  end

  def read(query, page, per_page) do
    page_query = query |> Query.limit(per_page) |> Query.offset((page - 1) * per_page)

    with {:ok, records} <- Ash.read(page_query),
         {:ok, count} <- Ash.count(Query.unset(query, [:sort, :load])) do
      {:ok, records, count}
    end
  end
end
