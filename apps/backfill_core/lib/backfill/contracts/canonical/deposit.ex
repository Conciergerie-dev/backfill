# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Deposit do
  @moduledoc """
  Canonical contract for persisted deposit payloads.

  This contract models the nested deposit shape emitted by
  `Backfill.Canonical.Deposit.to_map/1`. It is the contract-backed schema
  authority for generated JSON Schema artifacts and runtime validation.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:document_number, :string, label: "Document Number")

    field(:status, :string,
      required: true,
      label: "Status",
      enum: ~w(pending deposited void)
    )

    field(:currency, :string, required: true, label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total Amount")
    field(:deposit_date, :date, label: "Deposit Date")
    field(:memo, :string, label: "Memo")

    field(:deposit_to_account_id, :string,
      required: true,
      label: "Deposit To Account ID"
    )

    field(:deposit_to_account_code, :string, label: "Deposit To Account Code")
    field(:cashback_amount, :decimal, label: "Cash Back Amount")
    field(:cashback_account_id, :string, label: "Cash Back Account ID")
    field(:cashback_memo, :string, label: "Cash Back Memo")

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_key, :string, required: true, label: "Line Key")
          prop(:line_ref, :string, label: "Line Ref")

          prop(:source_document_type, :string,
            required: true,
            enum: ~w(payment sales_receipt other),
            label: "Source Document Type"
          )

          prop(:source_document_id, :string, label: "Source Document ID")
          prop(:source_document_number, :string, label: "Source Document Number")
          prop(:amount, :decimal, required: true, label: "Amount")
          prop(:currency, :string, label: "Currency")
          prop(:account_id, :string, label: "Line Posting Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:customer_id, :string, label: "Customer ID")
          prop(:description, :string, label: "Description")
          prop(:payment_method, :string, label: "Payment Method")
          prop(:check_number, :string, label: "Check Number")
          prop(:reference_number, :string, label: "Reference Number")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )

    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
