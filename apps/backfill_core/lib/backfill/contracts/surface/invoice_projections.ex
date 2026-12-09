# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.InvoiceProjections do
  @moduledoc """
  Invoice-first projection specs derived from the canonical invoice contract.
  """

  alias Backfill.Contracts.Canonical.Invoice, as: CanonicalInvoiceContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API/SDK-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :invoice_api,
      CanonicalInvoiceContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :subsidiary_id,
        :document_number,
        :document_date,
        :effective_date,
        :currency,
        :total_amount,
        :payment_status,
        :amount_paid,
        :balance_due,
        :subtotal,
        :tax_amount,
        :tax_behavior,
        :discount_amount,
        :discount_details,
        :shipping_details,
        :status,
        :issued_at,
        :due_at,
        :ship_method,
        :customer,
        :billing_address,
        :shipping_address,
        :lines,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for invoice list and dataset consumers.

  `due_date` is kept as a compatibility column name by the metadata layer, but
  it is sourced from canonical `due_at`. The accounting effective date remains
  available as its own optional column.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :invoice_list_view,
      CanonicalInvoiceContract,
      [
        :id,
        :document_date,
        :document_number,
        :subsidiary_id,
        :customer_name,
        :due_at,
        :effective_date,
        :total_amount,
        :tax_amount,
        :currency,
        :status,
        :source_system
      ],
      rename: %{
        customer_name: :customer,
        due_at: :due_date,
        status: :approval_status
      }
    )
  end

  @doc """
  Flat line-row projection intended for CSV/export-style consumers.
  """
  def csv_lines do
    ProjectionSupport.row_projection(
      :invoice_csv_lines,
      CanonicalInvoiceContract,
      :lines,
      [
        :source_id,
        :connection_id,
        :currency,
        :status,
        :issued_at,
        :due_at,
        :customer_name,
        "lines.line_number",
        "lines.description",
        "lines.amount",
        "lines.quantity",
        "lines.unit_amount",
        "lines.sku",
        "lines.account_id",
        "lines.tax_code",
        "lines.tax_amount",
        "lines.taxable_amount",
        "lines.tax_rate",
        "lines.tax_status",
        "lines.tax_exempt_reason",
        "lines.amount_includes_tax"
      ],
      rename: %{
        source_id: :invoice_id,
        "lines.line_number": :line_number,
        "lines.description": :line_description,
        "lines.amount": :line_amount,
        "lines.quantity": :line_quantity,
        "lines.unit_amount": :line_unit_amount,
        "lines.sku": :line_sku,
        "lines.account_id": :line_account_id,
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
  Flat row projection aligned to the current invoice export contract.

  Header-level totals are included as parent paths, so each emitted line row repeats
  subtotal/tax/discount values. That is intentional for denormalized export output.
  """
  def export_lines do
    ProjectionSupport.row_projection(
      :invoice_export_lines,
      CanonicalInvoiceContract,
      :lines,
      [
        :source_id,
        :customer_id,
        :customer_name,
        :status,
        :currency,
        :total_amount,
        :issued_at,
        :due_at,
        :terms,
        :source_system,
        :metadata,
        :subtotal,
        :tax_amount,
        :discount_amount,
        "lines.amount",
        "lines.description",
        "lines.quantity",
        "lines.unit_amount",
        "lines.tax_code",
        "lines.tax_amount",
        "lines.taxable_amount",
        "lines.tax_rate",
        "lines.tax_status",
        "lines.tax_exempt_reason",
        "lines.amount_includes_tax"
      ],
      rename: %{
        source_id: :invoice_id,
        status: :approval_status,
        "lines.amount": :line_amount,
        "lines.description": :line_description,
        "lines.quantity": :line_quantity,
        "lines.unit_amount": :line_unit_price,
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
  Nested input projection for invoice API create flows.

  This keeps header fields flat where the workflow already expects them, while
  deriving line-item shape from the canonical contract.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :invoice_create_input,
      CanonicalInvoiceContract,
      [
        :source_id,
        :document_number,
        :currency,
        :total_amount,
        :customer_id,
        :customer_name,
        :status,
        :issued_at,
        :due_at,
        :terms,
        :ship_method,
        :tax_behavior,
        :discount_details,
        :shipping_details,
        :billing_address,
        :shipping_address,
        :lines,
        :metadata
      ],
      rename: %{
        source_id: :invoice_id
      }
    )
  end

  @doc """
  JSON Schema for invoice create inputs.

  `invoice_id` is omitted from `required` because create flows generate one
  when callers do not provide it.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["invoice_id"]
    )
  end
end
