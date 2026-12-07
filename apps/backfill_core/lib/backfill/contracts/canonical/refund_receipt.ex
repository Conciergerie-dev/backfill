# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.RefundReceipt do
  @moduledoc """
  Canonical contract for persisted refund receipt payloads.

  This contract models the nested refund receipt shape emitted by
  `Backfill.Canonical.RefundReceipt.to_map/1`.
  """

  use Backfill.Contracts.Schema

  @line_detail_type Backfill.Contracts.Canonical.LineItemDetail.type()

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:document_number, :string, label: "Document Number")
    field(:status, :string, required: true, label: "Status")
    field(:reason, :string, label: "Reason")
    field(:memo, :string, label: "Memo")
    field(:refund_method, :string, label: "Refund Method")
    field(:currency, :string, required: true, label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total Amount")
    field(:subtotal, :decimal, label: "Subtotal")
    field(:tax_amount, :decimal, label: "Tax Amount")
    field(:discount_amount, :decimal, label: "Discount Amount")
    field(:document_date, :date, label: "Document Date")
    field(:effective_date, :date, label: "Effective Date")
    field(:refund_date, :datetime, label: "Refund Date")
    field(:customer_id, :string, label: "Customer ID")
    field(:payment_id, :string, label: "Payment ID")
    field(:original_payment_currency, :string, label: "Original Payment Currency")
    field(:charge_id, :string, label: "Charge ID")
    field(:deposit_to_account_id, :string, label: "Deposit To Account ID")
    field(:credit_memo_id, :string, label: "Credit Memo ID")
    field(:balance_transaction_id, :string, label: "Balance Transaction ID")
    field(:fee_amount, :decimal, label: "Fee Amount")
    field(:net_amount, :decimal, label: "Net Amount")
    field(:fee_details, array_of(:map), composite: true, default: [], label: "Fee Details")
    field(:source_currency, :string, label: "Source Currency")
    field(:settlement_currency, :string, label: "Settlement Currency")
    field(:exchange_rate, :decimal, label: "Exchange Rate")
    field(:billing_address, :map, composite: true, label: "Billing Address")
    field(:shipping_address, :map, composite: true, label: "Shipping Address")
    field(:billing_state, :string, label: "Billing State")
    field(:billing_country_code, :string, label: "Billing Country Code")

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

          prop(:detail, @line_detail_type, label: "Line Detail")
          prop(:description, :string, label: "Description")
          prop(:amount, :decimal, label: "Amount")
          prop(:currency, :string, label: "Currency")
          prop(:quantity, :decimal, label: "Quantity")
          prop(:unit_amount, :decimal, label: "Unit Amount")
          prop(:sku, :string, label: "SKU")
          prop(:product_id, :string, label: "Product ID")
          prop(:class_id, :string, label: "Class ID")
          prop(:location_id, :string, label: "Location ID")
          prop(:account_id, :string, label: "Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:tax_code, :string, label: "Tax Code")
          prop(:tax_amount, :decimal, label: "Tax Amount")
          prop(:taxable_amount, :decimal, label: "Taxable Amount")
          prop(:tax_rate, :decimal, label: "Tax Rate")

          prop(:tax_status, :string,
            label: "Tax Status",
            enum: ~w(taxable exempt zero_rated reverse_charge not_applicable)
          )

          prop(:tax_exempt_reason, :string, label: "Tax Exempt Reason")
          prop(:discount_amount, :decimal, label: "Discount Amount")
          prop(:amount_includes_tax, :boolean, label: "Amount Includes Tax")

          prop(
            :tax_details,
            array_of(
              object do
                prop(:tax_detail_ref, :string, required: true, label: "Tax Detail Ref")
                prop(:tax_name, :string, label: "Tax Name")
                prop(:tax_type, :string, label: "Tax Type")
                prop(:tax_code, :string, label: "Tax Code")
                prop(:jurisdiction_name, :string, label: "Jurisdiction Name")
                prop(:jurisdiction_code, :string, label: "Jurisdiction Code")
                prop(:jurisdiction_level, :string, label: "Jurisdiction Level")
                prop(:rate, :decimal, label: "Rate")
                prop(:taxable_amount, :decimal, label: "Taxable Amount")
                prop(:tax_amount, :decimal, required: true, label: "Tax Amount")
                prop(:amount_includes_tax, :boolean, required: true, label: "Amount Includes Tax")
                prop(:provider_key, :string, label: "Provider Key")
                prop(:provider_tax_rate_ref, :string, label: "Provider Tax Rate Ref")
                prop(:provider_detail_ref, :string, label: "Provider Detail Ref")
                prop(:taxability_reason, :string, label: "Taxability Reason")
                prop(:ship_to_ref, :string, label: "Ship To Ref")
                prop(:ship_from_ref, :string, label: "Ship From Ref")
                prop(:fulfillment_ref, :string, label: "Fulfillment Ref")
                prop(:allocation_ref, :string, label: "Allocation Ref")
                prop(:metadata, :map, label: "Metadata")
              end
            ),
            label: "Tax Details"
          )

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

    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:source_metadata, :map, composite: true, default: %{}, label: "Source Metadata")
    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
