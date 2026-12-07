# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Invoice do
  @moduledoc """
  Canonical contract for persisted invoice payloads.

  This contract models the normalized nested invoice document shape emitted by
  `Backfill.Canonical.Invoice.to_map/1`. All invoice-specific API, UI, export,
  and metadata views should derive from this contract through projections rather
  than from a separately maintained flat invoice contract.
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
    field(:currency, :string, required: true, label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total Amount")
    field(:subtotal, :decimal, label: "Subtotal")
    field(:tax_amount, :decimal, label: "Tax Amount")
    field(:tax_behavior, :string, label: "Tax Behavior", enum: ~w(inclusive exclusive))
    field(:discount_amount, :decimal, label: "Discount Amount")
    field(:discount_details, array_of(:map), composite: true, label: "Discount Details")
    field(:shipping_details, :map, composite: true, label: "Shipping Details")
    field(:status, :string, label: "Status")

    field(:approval_status, :string,
      label: "Approval Status",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:payment_status, :string,
      label: "Payment Status",
      enum: ~w(unpaid partially_paid paid uncollectible)
    )

    field(:amount_paid, :decimal, label: "Amount Paid")
    field(:balance_due, :decimal, label: "Balance Due")
    field(:document_date, :date, label: "Document Date")
    field(:effective_date, :date, label: "Effective Date")
    field(:issued_at, :datetime, label: "Issued At")
    field(:due_at, :datetime, label: "Due At")
    field(:paid_at, :datetime, label: "Paid At")
    field(:billing_period_start, :datetime, label: "Billing Period Start")
    field(:billing_period_end, :datetime, label: "Billing Period End")
    field(:terms, :string, label: "Terms")
    field(:memo, :string, label: "Memo")
    field(:ship_method, :string, label: "Ship Method")
    field(:customer_id, :string, label: "Customer ID")
    field(:customer_name, :string, label: "Customer Name")
    field(:billing_address, :map, composite: true, label: "Billing Address")
    field(:shipping_address, :map, composite: true, label: "Shipping Address")

    field(
      :customer,
      object do
        prop(:id, :string, label: "Customer ID")
        prop(:name, :string, label: "Customer Name")
        prop(:email, :string, label: "Customer Email")
        prop(:metadata, :map, label: "Customer Metadata")
      end,
      composite: true,
      label: "Customer"
    )

    field(
      :transactions,
      array_of(
        object do
          prop(:type, :string, label: "Type")
          prop(:status, :string, label: "Status")
          prop(:amount, :decimal, label: "Amount")
          prop(:currency, :string, label: "Currency")
          prop(:occurred_at, :datetime, label: "Occurred At")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      label: "Transactions"
    )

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
          prop(:description, :string, required: true, label: "Description")
          prop(:amount, :decimal, required: true, label: "Amount")
          prop(:currency, :string, label: "Currency")
          prop(:quantity, :decimal, label: "Quantity")
          prop(:unit_amount, :decimal, label: "Unit Amount")
          prop(:sku, :string, label: "SKU")
          prop(:product_id, :string, label: "Product ID")
          prop(:class_id, :string, label: "Class ID")
          prop(:location_id, :string, label: "Location ID")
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
          prop(:order_line_ref, :string, label: "Order Line Ref")
          prop(:fulfillment_line_ref, :string, label: "Fulfillment Line Ref")
          prop(:billing_period_start, :datetime, label: "Billing Period Start")
          prop(:billing_period_end, :datetime, label: "Billing Period End")
          prop(:subscription_item_id, :string, label: "Subscription Item ID")
          prop(:account_id, :string, label: "Account ID")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      required: true,
      composite: true,
      label: "Lines"
    )

    field(:products, array_of(:map), composite: true, label: "Products")
    field(:dimensions, :map, composite: true, label: "Dimensions")
    field(:metadata, :map, default: %{}, composite: true, label: "Metadata")
  end
end
