# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.PurchaseOrder do
  @moduledoc """
  Data contract for the PurchaseOrder canonical object.

  Supports both line-row mode (one CSV row per line item via flat `line_*`
  columns) and nested `lines` array mode for API/object projections.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:po_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "PO ID"
    )

    field(:document_number, :string, label: "Number", sortable: true)
    field(:vendor_id, :string, label: "Vendor ID")
    field(:vendor_name, :string, label: "Vendor", sortable: true)

    field(:approval_status, :string,
      label: "Status",
      sortable: true,
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:issued_at, :datetime, required: true, label: "Issue Date", sortable: true)
    field(:expected_date, :date, label: "Expected Date", sortable: true)
    field(:description, :string, label: "Description")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_key, :string, label: "Line Key")

          prop(:line_type, :string,
            label: "Line Type",
            enum: ~w(product service discount tax shipping subtotal description_only)
          )

          prop(:description, :string, label: "Description")
          prop(:amount, :decimal, label: "Amount")
          prop(:quantity, :decimal, label: "Quantity")
          prop(:unit_amount, :decimal, label: "Unit Amount")
          prop(:account_id, :string, label: "Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:class_id, :string, label: "Class ID")
          prop(:location_id, :string, label: "Location ID")
          prop(:tax_code, :string, label: "Tax Code")
          prop(:tax_amount, :decimal, label: "Tax Amount")
          prop(:received_quantity, :decimal, label: "Received Quantity")
          prop(:billed_quantity, :decimal, label: "Billed Quantity")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )

    # Flat line-row mode columns (CSV exports)
    field(:line_amount, :decimal, label: "Line Amount")
    field(:line_description, :string, label: "Line Description")
    field(:line_account_code, :string, label: "Line Account")
    field(:line_received_quantity, :decimal, label: "Line Received Quantity")
    field(:line_billed_quantity, :decimal, label: "Line Billed Quantity")
  end
end
