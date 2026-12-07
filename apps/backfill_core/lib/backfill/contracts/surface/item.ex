# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Item do
  @moduledoc """
  Canonical contract for persisted item payloads.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:connection_id, :string, label: "Connection ID")

    field(:product_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Product ID"
    )

    field(:name, :string, required: true, label: "Name", sortable: true)
    field(:description, :string, label: "Description")
    field(:sku, :string, label: "SKU", sortable: true)
    field(:active, :boolean, default: true, label: "Active")

    field(:type, :string,
      source: :item_type,
      label: "Type",
      sortable: true,
      enum: ~w(good service)
    )

    field(:unit_label, :string, label: "Unit")
    field(:is_sold, :boolean, label: "Sold")
    field(:is_purchased, :boolean, label: "Purchased")
    field(:track_inventory, :boolean, label: "Track Inventory")
    field(:unit_price, :decimal, label: "Price", sortable: true)
    field(:purchase_cost, :decimal, label: "Cost")
    field(:quantity_on_hand, :decimal, label: "Qty on Hand")
    field(:reorder_point, :decimal, label: "Reorder Point")
    field(:revenue_account_id, :string, label: "Revenue Account ID")
    field(:expense_account_id, :string, label: "Expense Account ID")
    field(:asset_account_id, :string, label: "Asset Account ID")
    field(:cogs_account_id, :string, label: "COGS Account ID")
    field(:preferred_vendor_id, :string, label: "Preferred Vendor ID")
    field(:class_id, :string, label: "Class ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")

    field(
      :locations,
      array_of(
        object do
          prop(:location_id, :string, label: "Location ID")
          prop(:quantity_on_hand, :decimal, label: "Quantity on Hand")
          prop(:reorder_point, :decimal, label: "Reorder Point")
        end
      ),
      composite: true,
      label: "Locations"
    )

    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
