# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BankTransaction do
  @moduledoc """
  Data contract for the Bank Transaction canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:transaction_id, :string, identity: true, source: :source_id, label: "Transaction ID")
    field(:bank_account_id, :string, required: true, label: "Bank Account ID")
    field(:amount, :decimal, required: true, label: "Amount", sortable: true)
    field(:currency, :string, default: "USD", label: "Currency")
    field(:posted_at, :datetime, required: true, label: "Posted", sortable: true)
    field(:description, :string, label: "Description")
    field(:merchant_name, :string, label: "Merchant", sortable: true)
    field(:category, :string, label: "Category")

    field(:transaction_type, :string,
      label: "Type",
      sortable: true,
      enum:
        ~w(expense deposit transfer_in transfer_out bank_fee refund credit_card_charge credit_card_payment credit_card_credit invoice_payment bill_payment)
    )

    field(:status, :string,
      default: "pending",
      label: "Status",
      sortable: true,
      enum: ~w(pending posted reconciled excluded)
    )

    field(:expense_account_id, :string, label: "Expense Account ID")
    field(:expense_account_code, :string, label: "Expense Account Code")
    field(:revenue_account_id, :string, label: "Revenue Account ID")
    field(:revenue_account_code, :string, label: "Revenue Account Code")
    field(:transfer_account_id, :string, label: "Transfer Account ID")
    field(:transfer_account_code, :string, label: "Transfer Account Code")
    field(:customer_id, :string, label: "Customer ID")
    field(:vendor_id, :string, label: "Vendor ID")
    field(:check_number, :string, label: "Check #")
    field(:reference_number, :string, label: "Reference #")
    field(:running_balance, :decimal, label: "Running Balance")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
