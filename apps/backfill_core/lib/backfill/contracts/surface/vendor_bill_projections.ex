# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorBillProjections do
  @moduledoc """
  Vendor bill projection specs derived from the canonical vendor bill contract.
  """

  alias Backfill.Contracts.Canonical.VendorBill, as: CanonicalVendorBillContract
  alias Backfill.Contracts.Canonical.VendorBillStatus
  alias Backfill.Contracts.ProjectionSupport

  @payment_status_values ~w(paid unpaid partially_paid uncollectible)

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :vendor_bill_api,
      CanonicalVendorBillContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :document_number,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :payment_status,
        :amount_paid,
        :amount_remaining,
        :document_date,
        :effective_date,
        :bill_date,
        :due_date,
        :paid_date,
        :vendor_id,
        :vendor_name,
        :proof,
        :vat_mention,
        :vat_to_check,
        :vat_allocation,
        :purchase_order_id,
        :is_1099_eligible,
        :form_1099_type,
        :lines,
        :dimensions,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for vendor bill list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :vendor_bill_list_view,
      CanonicalVendorBillContract,
      [
        :id,
        :document_date,
        :document_number,
        :vendor_id,
        :due_date,
        :total_amount,
        :currency,
        :approval_status,
        :source_system
      ],
      rename: %{
        vendor_id: :vendor
      }
    )
  end

  @doc """
  Flat line-row projection aligned to the current vendor bill export surface.
  """
  def export_lines do
    ProjectionSupport.row_projection(
      :vendor_bill_export_lines,
      CanonicalVendorBillContract,
      :lines,
      [
        :source_id,
        :connection_id,
        :document_number,
        :vendor_id,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :bill_date,
        :due_date,
        :source_system,
        :metadata,
        "lines.amount",
        "lines.description",
        "lines.quantity",
        "lines.unit_amount",
        "lines.account_id",
        "lines.account_code",
        "lines.tax_code",
        "lines.tax_amount",
        "lines.taxable_amount",
        "lines.tax_rate",
        "lines.tax_status",
        "lines.tax_exempt_reason",
        "lines.amount_includes_tax"
      ],
      rename: %{
        source_id: :bill_id,
        "lines.amount": :line_amount,
        "lines.description": :line_description,
        "lines.quantity": :line_quantity,
        "lines.unit_amount": :line_unit_price,
        "lines.account_id": :line_account_id,
        "lines.account_code": :line_account_code,
        "lines.tax_code": :line_tax_code,
        "lines.tax_amount": :line_tax_amount,
        "lines.taxable_amount": :line_taxable_amount,
        "lines.tax_rate": :line_tax_rate,
        "lines.tax_status": :line_tax_status,
        "lines.tax_exempt_reason": :line_tax_exempt_reason,
        "lines.amount_includes_tax": :line_amount_includes_tax
      }
    )
  end

  @doc """
  Nested input projection for vendor bill API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :vendor_bill_create_input,
      CanonicalVendorBillContract,
      [
        :source_id,
        :document_number,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :bill_date,
        :due_date,
        :vendor_id,
        :purchase_order_id,
        :is_1099_eligible,
        :form_1099_type,
        :lines,
        :dimensions,
        :metadata
      ],
      rename: %{
        source_id: :bill_id
      }
    )
  end

  @doc """
  JSON Schema for vendor bill create inputs.

  `bill_id` is omitted from `required` because create flows generate one when
  callers do not provide it.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["bill_id"]
    )
  end

  @doc """
  Nested input projection for vendor bill update flows.
  """
  def update_input do
    ProjectionSupport.object_projection(
      :vendor_bill_update_input,
      CanonicalVendorBillContract,
      [
        :document_number,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :bill_date,
        :due_date,
        :vendor_id,
        :is_1099_eligible,
        :form_1099_type,
        :metadata
      ]
    )
  end

  def update_input_schema do
    update_input()
    |> ProjectionSupport.update_input_json_schema()
    |> Map.update!("properties", fn properties ->
      properties
      |> Map.update!("status", fn schema ->
        schema
        |> Map.put("enum", VendorBillStatus.approval_values() ++ @payment_status_values)
        |> Map.put(
          "description",
          "Status alias. Approval statuses update approval_status; " <>
            "payment statuses update payment_status."
        )
      end)
      |> Map.update!("approval_status", fn schema ->
        Map.put(schema, "description", "Approval workflow status.")
      end)
      |> Map.put("payment_status", %{
        "type" => "string",
        "enum" => @payment_status_values,
        "description" => "Payment status for the vendor bill."
      })
    end)
  end
end
