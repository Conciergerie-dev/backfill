# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SavedViews.DatasetFilters do
  @moduledoc "Shared saved-view filter aliases and source-system selection."
  import Ecto.Query

  def maybe_filter_source(query, filters, keys) do
    source = if is_binary(keys), do: Map.get(filters, keys), else: filter_value(filters, keys)

    case source do
      "" -> query
      nil -> query
      source -> where(query, [r], r.source_system == ^source)
    end
  end

  def filter_value(filters, keys) when is_list(keys) do
    Enum.find_value(keys, fn key ->
      case Map.get(filters, key) do
        nil -> nil
        "" -> nil
        value -> value
      end
    end)
  end
end
