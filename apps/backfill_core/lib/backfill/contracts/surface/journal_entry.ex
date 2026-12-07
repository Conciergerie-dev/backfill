# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.JournalEntry do
  @moduledoc """
  Data contract for the Journal Entry canonical object.

  Uses line-row mode: one CSV row per line, grouped by entry_number.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:entry_number, :string, required: true, identity: true, label: "Entry #")
    field(:entry_date, :date, required: true, label: "Date", sortable: true)

    field(:status, :string,
      default: "posted",
      label: "Status",
      sortable: true,
      enum: ~w(draft posted void)
    )

    field(:memo, :string, label: "Memo")
    field(:source_system, :string, system: true, label: "Source")
    field(:currency, :string, label: "Legacy Currency")
    field(:functional_currency, :string, label: "Functional Currency")
    field(:primary_transaction_currency, :string, label: "Primary Transaction Currency")
    field(:rate_date, :date, label: "Rate Date")
    field(:rate_provenance, :map, label: "Rate Provenance")
    field(:currency_schema_version, :integer, label: "Currency Schema Version")
    field(:currency_conversion_status, :string, label: "Currency Conversion Status")
    # Line fields
    field(:account_id, :string, required: true, label: "Account ID")
    field(:account_code, :string, label: "Account Code")
    field(:account_name, :string, label: "Account Name")
    field(:debit_amount, :decimal, label: "Debit")
    field(:credit_amount, :decimal, label: "Credit")
    field(:transaction_currency, :string, label: "Transaction Currency")
    field(:transaction_debit_amount, :decimal, label: "Transaction Debit")
    field(:transaction_credit_amount, :decimal, label: "Transaction Credit")
    field(:functional_line_currency, :string, label: "Line Functional Currency")
    field(:functional_debit_amount, :decimal, label: "Functional Debit")
    field(:functional_credit_amount, :decimal, label: "Functional Credit")
    field(:exchange_rate, :decimal, label: "Exchange Rate")
    field(:exchange_rate_date, :date, label: "Exchange Rate Date")
    field(:exchange_rate_source, :string, label: "Exchange Rate Source")
    field(:exchange_rate_metadata, :map, label: "Exchange Rate Metadata")
    field(:valuation_basis, :string, label: "Valuation Basis")
    field(:dimensions, :map, default: %{}, label: "Dimensions")
    field(:line_memo, :string, label: "Line Memo")
  end
end
