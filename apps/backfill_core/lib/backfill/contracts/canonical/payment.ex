# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Payment do
  @moduledoc """
  Canonical contract for persisted payment payloads.

  This contract models the richer canonical payment shape emitted by
  `Backfill.Canonical.Payment.to_map/1`. Downstream API, and UI views should
  derive from this contract through projections instead of maintaining a separate
  flat payment contract as a second authority.
  """

  use Backfill.Contracts.Schema

  @statuses ~w(pending completed failed refunded void)
  @payment_method_types Backfill.Canonical.PaymentMethodType.types()

  contract do
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:amount, :decimal, required: true, label: "Amount")
    field(:currency, :string, required: true, label: "Currency")
    field(:status, :string, required: true, label: "Status", enum: @statuses)
    field(:customer_id, :string, label: "Customer ID")
    field(:invoice_id, :string, label: "Invoice ID")
    field(:payment_method, :string, label: "Payment Method")

    field(:payment_method_type, :string,
      label: "Payment Method Type",
      enum: @payment_method_types
    )

    field(:payment_method_details, :map,
      composite: true,
      default: %{},
      label: "Payment Method Details"
    )

    field(:reference_number, :string, label: "Reference Number")
    field(:memo, :string, label: "Memo")
    field(:deposit_to_account_id, :string, label: "Deposit Account ID")
    field(:deposit_to_account_code, :string, label: "Deposit Account Code")
    field(:fees, :decimal, label: "Fees")
    field(:balance_transaction_id, :string, label: "Balance Transaction ID")
    field(:fee_amount, :decimal, label: "Fee Amount")
    field(:net_amount, :decimal, label: "Net Amount")
    field(:tax_amount, :decimal, label: "Tax Amount")
    field(:fee_details, array_of(:map), composite: true, default: [], label: "Fee Details")
    field(:settlement_payout_id, :string, label: "Settlement Payout ID")
    field(:source_currency, :string, label: "Source Currency")
    field(:settlement_currency, :string, label: "Settlement Currency")
    field(:exchange_rate, :decimal, label: "Exchange Rate")
    field(:occurred_at, :datetime, label: "Occurred At")
    field(:settled_at, :datetime, label: "Settled At")
    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:source_metadata, :map, composite: true, default: %{}, label: "Source Metadata")
    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")

    field(
      :allocations,
      array_of(
        object do
          prop(:allocation_id, :string, label: "Allocation ID")
          prop(:invoice_id, :string, required: true, label: "Invoice ID")
          prop(:amount, :decimal, required: true, label: "Amount")
          prop(:allocated_at, :datetime, label: "Allocated At")
          prop(:document_amount, :decimal, label: "Applied Document Amount")
          prop(:document_currency, :string, label: "Document Currency")
          prop(:settlement_amount, :decimal, label: "Applied Settlement Amount")
          prop(:settlement_currency, :string, label: "Settlement Currency")
          prop(:original_document_amount, :decimal, label: "Original Document Amount")

          prop(:original_functional_carrying_amount, :decimal,
            label: "Original Functional Carrying Amount"
          )

          prop(:previously_applied_document_amount, :decimal,
            label: "Previously Applied Document Amount"
          )

          prop(:previously_relieved_functional_amount, :decimal,
            label: "Previously Relieved Functional Amount"
          )

          prop(:historical_rate, :decimal, label: "Historical Rate")
          prop(:historical_rate_date, :date, label: "Historical Rate Date")
          prop(:historical_rate_source, :string, label: "Historical Rate Source")
          prop(:historical_rate_metadata, :map, label: "Historical Rate Metadata")

          prop(
            :operational_adjustments,
            array_of(
              object do
                prop(:type, :string,
                  required: true,
                  enum: ~w(fee discount write_off refund overpayment),
                  label: "Adjustment Type"
                )

                prop(:account_id, :string, required: true, label: "Account ID")
                prop(:side, :string, required: true, enum: ~w(debit credit), label: "Side")
                prop(:transaction_amount, :decimal, required: true, label: "Transaction Amount")

                prop(:transaction_currency, :string,
                  required: true,
                  label: "Transaction Currency"
                )

                prop(:functional_amount, :decimal, required: true, label: "Functional Amount")
                prop(:exchange_rate, :decimal, required: true, label: "Exchange Rate")
                prop(:exchange_rate_date, :date, required: true, label: "Exchange Rate Date")

                prop(:exchange_rate_source, :string,
                  required: true,
                  label: "Exchange Rate Source"
                )

                prop(:exchange_rate_metadata, :map, label: "Exchange Rate Metadata")
              end
            ),
            composite: true,
            default: [],
            label: "Operational Adjustments"
          )

          prop(:final_allocation, :boolean, default: false, label: "Final Allocation")
        end
      ),
      composite: true,
      label: "Allocations"
    )
  end
end
