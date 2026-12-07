# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.SalesOrder do
  @moduledoc """
  Canonical contract for persisted sales order payloads.

  This contract models the nested sales order shape emitted by
  `Backfill.Canonical.SalesOrder.to_map/1`.
  """

  use Backfill.Contracts.Schema

  @statuses ~w(draft open partially_fulfilled fulfilled partially_invoiced invoiced closed canceled void)
  @line_detail_type Backfill.Contracts.Canonical.LineItemDetail.type()

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:document_number, :string, label: "Document Number")
    field(:order_type, :string, label: "Order Type")
    field(:description, :string, label: "Description")
    field(:memo, :string, label: "Memo")
    field(:status, :string, required: true, label: "Status", enum: @statuses)

    field(:approval_status, :string,
      label: "Approval Status",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:currency, :string, required: true, label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total Amount")
    field(:issued_at, :datetime, label: "Issued At")
    field(:closed_at, :datetime, label: "Closed At")
    field(:invoiced_at, :datetime, label: "Invoiced At")
    field(:fulfilled_at, :datetime, label: "Fulfilled At")
    field(:customer_id, :string, label: "Customer ID")
    field(:subscription_id, :string, label: "Subscription ID")
    field(:parent_order_id, :string, label: "Parent Order ID")
    field(:term_months, :integer, label: "Term Months")
    field(:term_start_date, :date, label: "Term Start Date")
    field(:term_end_date, :date, label: "Term End Date")
    field(:renewal_type, :string, label: "Renewal Type")
    field(:billing_schedule, :string, label: "Billing Schedule")
    field(:minimum_commitment, :decimal, label: "Minimum Commitment")
    field(:source_currency, :string, label: "Source Currency")
    field(:settlement_currency, :string, label: "Settlement Currency")
    field(:exchange_rate, :decimal, label: "Exchange Rate")

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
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
          prop(:quote_line_ref, :string, label: "Quote Line Ref")
          prop(:fulfillment_status, :string, label: "Fulfillment Status")
          prop(:fulfilled_quantity, :decimal, label: "Fulfilled Quantity")
          prop(:invoiced_quantity, :decimal, label: "Invoiced Quantity")
          prop(:billing_period_start, :datetime, label: "Billing Period Start")
          prop(:billing_period_end, :datetime, label: "Billing Period End")
          prop(:dimensions, :map, label: "Dimensions")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      default: [],
      label: "Lines"
    )

    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
