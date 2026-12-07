# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.JournalEntry do
  @moduledoc """
  Canonical contract for journal entry payloads.

  Lines are account-id-first. `account_code` remains optional snapshot data for
  display and legacy import/export compatibility.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, label: "Connection ID")
    field(:entry_number, :string, label: "Entry Number")
    field(:entry_date, :date, required: true, label: "Entry Date")
    field(:document_date, :date, label: "Document Date")
    field(:effective_date, :date, label: "Effective Date")
    field(:posting_period, :string, label: "Posting Period")

    field(:status, :string,
      required: true,
      label: "Status",
      enum: ~w(draft posted pending_reversal reversed superseded deleted)
    )

    field(:approval_status, :string,
      label: "Approval Status",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:memo, :string, label: "Memo")
    field(:reverses_entry_id, :string, label: "Reverses Entry ID")
    field(:currency, :string, label: "Currency")
    field(:functional_currency, :string, label: "Functional Currency")
    field(:primary_transaction_currency, :string, label: "Primary Transaction Currency")
    field(:rate_date, :date, label: "Rate Date")
    field(:rate_provenance, :map, label: "Rate Provenance")
    field(:currency_schema_version, :integer, label: "Currency Schema Version")

    field(:currency_conversion_status, :string,
      label: "Currency Conversion Status",
      enum: ~w(complete not_required missing_rate legacy_unresolved)
    )

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_ref, :string, label: "Line Ref")
          prop(:account_id, :string, required: true, label: "Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:debit_amount, :decimal, label: "Debit Amount")
          prop(:credit_amount, :decimal, label: "Credit Amount")
          prop(:transaction_currency, :string, label: "Transaction Currency")
          prop(:transaction_debit_amount, :decimal, label: "Transaction Debit Amount")
          prop(:transaction_credit_amount, :decimal, label: "Transaction Credit Amount")
          prop(:functional_currency, :string, label: "Functional Currency")
          prop(:functional_debit_amount, :decimal, label: "Functional Debit Amount")
          prop(:functional_credit_amount, :decimal, label: "Functional Credit Amount")
          prop(:exchange_rate, :decimal, label: "Exchange Rate")
          prop(:exchange_rate_date, :date, label: "Exchange Rate Date")
          prop(:exchange_rate_source, :string, label: "Exchange Rate Source")
          prop(:exchange_rate_metadata, :map, label: "Exchange Rate Metadata")

          prop(:valuation_basis, :string,
            label: "Valuation Basis",
            enum: ~w(current historical closing functional_residual)
          )

          prop(:description, :string, label: "Description")
          prop(:class_id, :string, label: "Class ID")
          prop(:location_id, :string, label: "Location ID")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      required: true,
      composite: true,
      default: [],
      label: "Lines"
    )

    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
