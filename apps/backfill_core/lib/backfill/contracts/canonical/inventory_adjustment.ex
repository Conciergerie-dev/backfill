# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.InventoryAdjustment do
  @moduledoc """
  Canonical contract for persisted inventory adjustment payloads.

  This contract models inventory adjustment lines and the header fields needed
  to value the adjustment without relying on hand-maintained JSON schemas.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:connection_id, :string, required: true, label: "Connection ID")
    field(:adjustment_id, :string, label: "Adjustment ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:document_number, :string, label: "Document Number")
    field(:adjustment_account_id, :string, label: "Adjustment Account ID")
    field(:total_amount, :decimal, label: "Total Amount")
    field(:currency, :string, label: "Currency")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:status, :string, label: "Status")
    field(:adjustment_date, :date, label: "Adjustment Date")

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_ref, :string, label: "Line Ref")
          prop(:product_id, :string, label: "Product ID")
          prop(:sku, :string, label: "SKU")
          prop(:description, :string, label: "Description")
          prop(:quantity_before, :decimal, label: "Quantity Before")
          prop(:quantity_after, :decimal, label: "Quantity After")
          prop(:quantity_adjusted, :decimal, label: "Quantity Adjusted")
          prop(:unit_cost, :decimal, label: "Unit Cost")
          prop(:amount, :decimal, label: "Amount")
          prop(:account_id, :string, label: "Account ID")
          prop(:location_id, :string, label: "Location ID")
          prop(:class_id, :string, label: "Class ID")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )

    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
