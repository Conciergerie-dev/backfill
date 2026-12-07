# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Items.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.Item
  alias BackfillWeb.Api.ListFilters

  def build_index_query(params, %{limit: limit, offset: offset}) do
    type_param = params["type"] || params["item_type"]
    type_param_name = if Map.has_key?(params, "type"), do: "type", else: "item_type"

    with {:ok, item_type} <- ListFilters.validate_item_type(type_param, type_param_name) do
      query =
        Item
        |> maybe_filter_name(params["name"])
        |> maybe_filter_type(item_type)
        |> sort(inserted_at: :desc)
        |> offset(offset)
        |> limit(limit)

      {:ok, query}
    end
  end

  defp maybe_filter_name(query, nil), do: query
  defp maybe_filter_name(query, name), do: filter(query, contains(name, ^name))

  defp maybe_filter_type(query, nil), do: query
  defp maybe_filter_type(query, type), do: filter(query, item_type == ^type)
end
