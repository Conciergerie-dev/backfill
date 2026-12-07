# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Expense do
  @moduledoc """
  Data contract for the Expense canonical object.
  """
  use Backfill.Contracts.Schema

  @payment_method_types Backfill.Canonical.PaymentMethodType.types()

  contract do
    field(:expense_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Expense ID"
    )

    field(:expense_number, :string, label: "Number", sortable: true)
    field(:amount, :decimal, required: true, label: "Amount", sortable: true)
    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:tax_amount, :decimal, label: "Tax")
    field(:document_date, :date, label: "Document Date", sortable: true)
    field(:effective_date, :date, label: "Effective Date")
    field(:expense_date, :date, required: true, label: "Date", sortable: true)

    field(:approval_status, :string,
      label: "Status",
      sortable: true,
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:category, :string, label: "Category")
    field(:description, :string, label: "Description")
    field(:vendor_id, :string, label: "Vendor ID")
    field(:vendor_name, :string, label: "Vendor", sortable: true)
    field(:expense_account_code, :string, label: "Expense Account")
    field(:expense_account_id, :string, label: "Expense Account ID")
    field(:payment_method, :string, label: "Payment Method")

    field(:payment_method_type, :string,
      label: "Payment Method Type",
      enum: @payment_method_types
    )

    field(:payment_method_details, :map, default: %{}, label: "Payment Method Details")
    field(:payment_account_id, :string, label: "Payment Account")
    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")
    field(:receipt_url, :string, label: "Receipt URL")
    field(:line_items, array_of(:map), default: [], label: "Line Items")
    field(:dimensions, :map, default: %{}, label: "Dimensions")
    field(:source_system, :string, system: true, label: "Source", sortable: true)
    field(:metadata, :map, default: %{})
  end
end
