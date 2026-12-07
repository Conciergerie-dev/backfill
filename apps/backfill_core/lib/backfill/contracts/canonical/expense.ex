# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Expense do
  @moduledoc """
  Canonical contract for persisted expense payloads.

  This contract models the nested expense shape emitted by
  `Backfill.Canonical.Expense.to_map/1`. It is the contract-backed schema
  authority for generated JSON Schema artifacts and runtime validation.
  """

  use Backfill.Contracts.Schema

  @line_detail_type Backfill.Contracts.Canonical.LineItemDetail.type()

  @payment_method_types Backfill.Canonical.PaymentMethodType.types()

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:amount, :decimal, required: true, label: "Amount")
    field(:currency, :string, required: true, label: "Currency")
    field(:tax_amount, :decimal, label: "Tax Amount")

    field(:approval_status, :string,
      label: "Approval Status",
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:document_date, :date, label: "Document Date")
    field(:effective_date, :date, label: "Effective Date")
    field(:expense_date, :date, label: "Expense Date")
    field(:status, :string, required: true, label: "Status")
    field(:transaction_type, :string, label: "Transaction Type", enum: ~w(expense refund))
    field(:category, :string, label: "Category")
    field(:description, :string, label: "Description")
    field(:memo, :string, label: "Memo")
    field(:expense_account_id, :string, label: "Expense Account ID")
    field(:expense_account_code, :string, label: "Expense Account Code")
    field(:vendor_id, :string, label: "Vendor ID")
    field(:vendor_name, :string, label: "Vendor Name")
    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")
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

    field(:payment_account_id, :string, label: "Payment Account ID")

    field(
      :lines,
      array_of(
        object do
          prop(:line_number, :integer, label: "Line Number")
          prop(:line_key, :string, label: "Line Key")

          prop(:line_type, :string,
            label: "Line Type",
            enum: ~w(product service discount tax shipping subtotal description_only)
          )

          prop(:detail, @line_detail_type, label: "Line Detail")
          prop(:description, :string, label: "Description")
          prop(:amount, :decimal, label: "Amount")
          prop(:quantity, :decimal, label: "Quantity")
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

          prop(:expense_account_id, :string, label: "Expense Account ID")
          prop(:expense_account_code, :string, label: "Expense Account Code")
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
