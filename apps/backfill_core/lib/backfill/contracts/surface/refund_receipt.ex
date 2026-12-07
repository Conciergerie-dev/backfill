# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.RefundReceipt do
  @moduledoc """
  Data contract for the Refund Receipt canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:refund_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Refund ID"
    )

    field(:document_number, :string, label: "Number", sortable: true)
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:customer_id, :string, label: "Customer ID")
    field(:customer_name, :string, label: "Customer", sortable: true)
    field(:payment_id, :string, label: "Payment ID")
    field(:original_payment_currency, :string, label: "Original Payment Currency")
    field(:charge_id, :string, label: "Charge ID")
    field(:deposit_to_account_id, :string, label: "Deposit To Account ID")
    field(:credit_memo_id, :string, label: "Credit Memo ID")

    field(:status, :string,
      label: "Status",
      sortable: true,
      enum: ~w(pending succeeded failed canceled)
    )

    field(:reason, :string, label: "Reason")
    field(:memo, :string, label: "Memo")
    field(:refund_method, :string, label: "Refund Method")
    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:subtotal, :decimal, label: "Subtotal")
    field(:tax_amount, :decimal, label: "Tax Amount")
    field(:discount_amount, :decimal, label: "Discount Amount")
    field(:net_amount, :decimal, label: "Net Amount", sortable: true)
    field(:balance_transaction_id, :string, label: "Balance Transaction ID")
    field(:fee_amount, :decimal, label: "Fee Amount")
    field(:fee_details, array_of(:map), composite: true, default: [], label: "Fee Details")
    field(:source_currency, :string, label: "Source Currency")
    field(:settlement_currency, :string, label: "Settlement Currency")
    field(:exchange_rate, :decimal, label: "Exchange Rate")
    field(:document_date, :date, label: "Document Date", sortable: true)
    field(:effective_date, :date, label: "Effective Date")
    field(:refund_date, :datetime, required: true, label: "Refund Date", sortable: true)
    field(:source_system, :string, system: true, label: "Source")
    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:source_metadata, :map, composite: true, default: %{}, label: "Source Metadata")
    field(:billing_address, :map, composite: true, label: "Billing Address")
    field(:shipping_address, :map, composite: true, label: "Shipping Address")
    field(:billing_state, :string, label: "Billing State")
    field(:billing_country_code, :string, label: "Billing Country Code")
    field(:metadata, :map, default: %{})

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_key, :string, label: "Line Key")
          prop(:line_ref, :string, label: "Line Ref")

          prop(:line_type, :string,
            label: "Line Type",
            enum: ~w(product service discount tax shipping subtotal description_only)
          )

          prop(:detail, :map, label: "Detail")
          prop(:description, :string, label: "Description")
          prop(:amount, :decimal, label: "Amount")
          prop(:currency, :string, label: "Currency")
          prop(:quantity, :decimal, label: "Quantity")
          prop(:unit_amount, :decimal, label: "Unit Amount")
          prop(:sku, :string, label: "SKU")
          prop(:product_id, :string, label: "Product ID")
          prop(:account_id, :string, label: "Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:class_id, :string, label: "Class ID")
          prop(:location_id, :string, label: "Location ID")
          prop(:tax_code, :string, label: "Tax Code")
          prop(:tax_amount, :decimal, label: "Tax Amount")
          prop(:taxable_amount, :decimal, label: "Taxable Amount")
          prop(:tax_rate, :decimal, label: "Tax Rate")
          prop(:tax_status, :string, label: "Tax Status")
          prop(:tax_exempt_reason, :string, label: "Tax Exempt Reason")
          prop(:discount_amount, :decimal, label: "Discount Amount")
          prop(:amount_includes_tax, :boolean, label: "Amount Includes Tax")
          prop(:tax_details, array_of(:map), label: "Tax Details")
          prop(:product, :map, label: "Product")
          prop(:payment_line_ref, :string, label: "Payment Line Ref")
          prop(:charge_line_ref, :string, label: "Charge Line Ref")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )
  end
end
