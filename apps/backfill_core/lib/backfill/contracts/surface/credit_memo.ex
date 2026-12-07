# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CreditMemo do
  @moduledoc """
  Data contract for the Credit Memo canonical object.

  Uses line-row mode: one CSV row per line item, grouped by memo_id.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:memo_id, :string, required: true, identity: true, source: :source_id, label: "Memo ID")
    field(:document_number, :string, label: "Number", sortable: true)
    field(:customer_id, :string, label: "Customer ID")
    field(:customer_name, :string, label: "Customer", sortable: true)
    field(:invoice_id, :string, label: "Invoice ID")

    field(:status, :string,
      label: "Status",
      sortable: true,
      source: :application_status,
      enum: ~w(open partially_applied applied void)
    )

    field(:approval_status, :string,
      label: "Approval",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:amount_applied, :decimal, label: "Applied")
    field(:amount_remaining, :decimal, label: "Remaining")
    field(:issued_at, :datetime, label: "Issue Date", sortable: true)
    field(:dimensions, :map, default: %{}, label: "Dimensions")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
    # Line fields
    field(:line_amount, :decimal, label: "Line Amount")
    field(:line_description, :string, label: "Line Description")
    field(:line_account_code, :string, label: "Line Account")
  end
end
