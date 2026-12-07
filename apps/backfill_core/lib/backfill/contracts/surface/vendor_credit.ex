# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
defmodule Backfill.Contracts.Surface.VendorCredit do
  @moduledoc """
  Data contract for the Vendor Credit canonical object.

  Supports both line-row mode (flat `line_*` columns for CSV export) and
  nested `lines` array mode (used by API projections).
  """
  use Backfill.Contracts.Schema

  contract do
    field(:credit_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Credit ID"
    )

    field(:document_number, :string, label: "Number", sortable: true)
    field(:vendor_id, :string, label: "Vendor ID")
    field(:vendor_name, :string, label: "Vendor", sortable: true)

    field(:approval_status, :string,
      label: "Status",
      sortable: true,
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:application_status, :string,
      label: "Application",
      sortable: true,
      enum: ~w(open partially_applied applied)
    )

    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:amount_remaining, :decimal, label: "Remaining", sortable: true)
    field(:document_date, :date, label: "Document Date", sortable: true)
    field(:effective_date, :date, label: "Effective Date", sortable: true)
    field(:credit_date, :date, required: true, label: "Credit Date", sortable: true)
    field(:description, :string, label: "Description")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
    # Line fields
    field(:line_amount, :decimal, label: "Line Amount")
    field(:line_description, :string, label: "Line Description")
    field(:line_account_code, :string, label: "Line Account")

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
          prop(:bill_line_ref, :string, label: "Bill Line Ref")
          prop(:reason_code, :string, label: "Reason Code")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )
  end
end
