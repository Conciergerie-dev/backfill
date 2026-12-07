# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.SalesReceipt do
  @moduledoc """
  Data contract for the Sales Receipt canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:receipt_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Receipt ID"
    )

    field(:document_number, :string, label: "Number", sortable: true)
    field(:customer_id, :string, label: "Customer ID")
    field(:customer_name, :string, label: "Customer", sortable: true)

    field(:approval_status, :string,
      label: "Status",
      sortable: true,
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:receipt_date, :date, required: true, label: "Date", sortable: true)
    field(:description, :string, label: "Description")
    field(:revenue_account_id, :string, label: "Revenue Account")
    field(:deposit_account_id, :string, label: "Deposit Account")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
