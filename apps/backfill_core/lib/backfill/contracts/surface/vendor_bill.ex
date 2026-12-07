# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorBill do
  @moduledoc """
  Data contract for the Vendor Bill canonical object.

  Uses line-row mode: one CSV row per line item, grouped by bill_id.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:bill_id, :string, required: true, identity: true, source: :source_id, label: "Bill ID")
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
    field(:document_date, :date, label: "Document Date", sortable: true)
    field(:effective_date, :date, label: "Effective Date", sortable: true)
    field(:bill_date, :date, required: true, label: "Bill Date", sortable: true)
    field(:due_date, :date, label: "Due Date", sortable: true)
    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
    # Line fields
    field(:line_amount, :decimal, label: "Line Amount")
    field(:line_description, :string, label: "Line Description")
    field(:line_account_code, :string, label: "Line Account")
  end
end
