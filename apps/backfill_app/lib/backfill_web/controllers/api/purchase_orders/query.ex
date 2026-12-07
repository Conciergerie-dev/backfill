# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PurchaseOrders.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.PurchaseOrder
  alias BackfillWeb.Api.ListFilters

  @approval_values %{
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "approved" => :approved,
    "rejected" => :rejected,
    "void" => :void
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      PurchaseOrder
      |> load([:vendor, :document_lines])
      |> maybe_filter_vendor(params["vendor_id"])
      |> sort(issued_at: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum(
             base,
             :approval_status,
             params["approval_status"] || params["status"],
             @approval_values,
             if(params["approval_status"], do: "approval_status", else: "status")
           ) do
      ListFilters.apply_date_range(
        query,
        :issued_at,
        params["start_date"],
        params["end_date"],
        :datetime
      )
    end
  end

  def load_relationships(query), do: load(query, [:vendor, :document_lines])

  defp maybe_filter_vendor(query, nil), do: query
  defp maybe_filter_vendor(query, ""), do: query
  defp maybe_filter_vendor(query, vendor_id), do: filter(query, vendor_id == ^vendor_id)
end
