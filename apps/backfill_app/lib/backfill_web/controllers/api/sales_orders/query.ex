# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesOrders.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.SalesOrder
  alias BackfillWeb.Api.ListFilters

  @status_values %{
    "draft" => :draft,
    "open" => :open,
    "closed" => :closed,
    "void" => :void
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      SalesOrder
      |> load([:customer, :document_lines])
      |> maybe_filter_customer(params["customer_id"])
      |> sort(issued_at: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum(base, :status, params["status"], @status_values, "status") do
      ListFilters.apply_date_range(
        query,
        :issued_at,
        params["start_date"],
        params["end_date"],
        :datetime
      )
    end
  end

  def load_relationships(query), do: load(query, [:customer, :document_lines])

  defp maybe_filter_customer(query, nil), do: query
  defp maybe_filter_customer(query, ""), do: query
  defp maybe_filter_customer(query, customer_id), do: filter(query, customer_id == ^customer_id)
end
