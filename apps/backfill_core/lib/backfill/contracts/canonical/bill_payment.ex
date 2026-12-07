# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.BillPayment do
  @moduledoc """
  Canonical contract for persisted bill payment payloads.

  This contract models the normalized bill payment shape emitted by
  `Backfill.Canonical.BillPayment.to_map/1`. Downstream API, and
  list/dataset consumers should derive projections from this contract instead of
  maintaining a second flat bill payment authority.
  """

  use Backfill.Contracts.Schema

  @payment_method_types Backfill.Canonical.PaymentMethodType.types()

  contract do
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:vendor_id, :string, required: true, label: "Vendor ID")
    field(:bill_id, :string, label: "Bill ID")
    field(:payment_number, :string, label: "Payment Number")
    field(:amount, :decimal, required: true, label: "Amount")
    field(:currency, :string, required: true, label: "Currency")
    field(:payment_date, :date, label: "Payment Date")
    field(:payment_method, :string, label: "Payment Method")
    field(:payment_account_id, :string, label: "Payment Account ID")

    field(:payment_method_type, :string,
      label: "Payment Method Type",
      enum: @payment_method_types
    )

    field(:payment_method_details, :map,
      composite: true,
      default: %{},
      label: "Payment Method Details"
    )

    field(:memo, :string, label: "Memo")
    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")

    field(:approval_status, :string,
      label: "Approval Status",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:status, :string,
      required: true,
      label: "Status",
      enum: ~w(pending completed void)
    )

    field(
      :allocations,
      array_of(
        object do
          prop(:allocation_id, :string, label: "Allocation ID")
          prop(:bill_id, :string, required: true, label: "Bill ID")
          prop(:amount, :decimal, required: true, label: "Amount")
          prop(:allocated_on, :date, label: "Allocated On")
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
      default: [],
      label: "Allocations"
    )

    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
