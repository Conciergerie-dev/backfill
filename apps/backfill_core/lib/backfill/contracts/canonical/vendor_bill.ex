# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.VendorBill do
  @moduledoc """
  Canonical contract for persisted vendor bill payloads.

  This contract models the normalized nested vendor bill shape emitted by
  `Backfill.Canonical.VendorBill.to_map/1`. Downstream API, CSV, and UI
  surfaces can move to projections derived from this contract instead of
  maintaining a second flat authority.
  """

  use Backfill.Contracts.Schema

  @line_detail_type Backfill.Contracts.Canonical.LineItemDetail.type()

  alias Backfill.Contracts.Canonical.VendorBillStatus

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:document_number, :string, label: "Document Number")

    field(:status, :string,
      required: true,
      label: "Status",
      enum: VendorBillStatus.canonical_values()
    )

    field(:approval_status, :string,
      label: "Approval Status",
      enum: VendorBillStatus.approval_values()
    )

    field(:payment_status, :string,
      label: "Payment Status",
      enum: ~w(unpaid partially_paid paid uncollectible)
    )

    field(:submitted_at, :datetime, label: "Submitted At")
    field(:approved_at, :datetime, label: "Approved At")
    field(:approved_by, :string, label: "Approved By")
    field(:currency, :string, required: true, label: "Currency")
    field(:memo, :string, label: "Memo")
    field(:total_amount, :decimal, required: true, label: "Total Amount")
    field(:subtotal, :decimal, label: "Subtotal")
    field(:tax_amount, :decimal, label: "Tax Amount")
    field(:discount_amount, :decimal, label: "Discount Amount")
    field(:amount_paid, :decimal, label: "Amount Paid")
    field(:amount_remaining, :decimal, label: "Amount Remaining")
    field(:document_date, :date, label: "Document Date")
    field(:effective_date, :date, label: "Effective Date")
    field(:bill_date, :date, label: "Bill Date")
    field(:due_date, :date, label: "Due Date")
    field(:paid_date, :date, label: "Paid Date")
    field(:vendor_id, :string, required: true, label: "Vendor ID")
    field(:vendor_name, :string, label: "Vendor Name")

    # Fork: what the bill rests on; a receipt still waits for the supplier's invoice.
    field(:proof, :string, label: "Proof", enum: ~w(invoice receipt))
    # Fork: VAT as read on the document, and how much of it the company may deduct.
    field(:vat_mention, :string,
      label: "VAT Mention",
      enum: ~w(none reverse_charge not_applicable_293b exempt)
    )

    field(:vat_to_check, :boolean, label: "VAT To Check")
    field(:vat_allocation, :string, label: "VAT Allocation", enum: ~w(taxed exempt shared))
    field(:purchase_order_id, :string, label: "Purchase Order ID")
    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")
    field(:billing_address, :map, label: "Billing Address")
    field(:shipping_address, :map, label: "Shipping Address")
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
          prop(:account_id, :string, label: "Account ID")
          prop(:account_code, :string, label: "Account Code")
          prop(:billable, :boolean, label: "Billable")
          prop(:customer_id, :string, label: "Customer ID")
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
