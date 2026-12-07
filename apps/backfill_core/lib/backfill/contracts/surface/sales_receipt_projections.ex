# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.SalesReceiptProjections do
  @moduledoc """
  Sales receipt projection specs derived from the canonical sales receipt contract.
  """

  alias Backfill.Contracts.Canonical.SalesReceipt, as: CanonicalSalesReceiptContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :sales_receipt_api,
      CanonicalSalesReceiptContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :document_number,
        :customer_id,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :subtotal,
        :tax_amount,
        :discount_amount,
        :payment_method,
        :document_date,
        :effective_date,
        :receipt_date,
        :sales_rep_id,
        :ship_method,
        :revenue_account_id,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :location_id,
        :register_id,
        :memo,
        :lines,
        :dimensions,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for sales receipt list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :sales_receipt_list_view,
      CanonicalSalesReceiptContract,
      [
        :document_date,
        :effective_date,
        :receipt_date,
        :document_number,
        :customer_id,
        :total_amount,
        :currency,
        :payment_method,
        :status,
        :approval_status,
        :source_system
      ]
    )
  end

  @doc """
  Nested input projection for sales receipt API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :sales_receipt_create_input,
      CanonicalSalesReceiptContract,
      [
        :source_id,
        :document_number,
        :customer_id,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :payment_method,
        :document_date,
        :effective_date,
        :receipt_date,
        :sales_rep_id,
        :ship_method,
        :revenue_account_id,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :location_id,
        :register_id,
        :memo,
        :lines,
        :dimensions,
        :metadata
      ],
      rename: %{
        source_id: :receipt_id,
        lines: :line_items
      }
    )
  end

  @doc """
  JSON Schema for sales receipt create inputs.

  `receipt_id` is omitted from `required` because ordinary create flows always
  generate server-owned source identity. `status` is omitted because MCP and
  API callers default it differently.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["receipt_id", "status"]
    )
  end

  @doc """
  Nested input projection for sales receipt update flows.
  """
  def update_input do
    ProjectionSupport.object_projection(
      :sales_receipt_update_input,
      CanonicalSalesReceiptContract,
      [
        :currency,
        :total_amount,
        :approval_status,
        :document_date,
        :effective_date,
        :receipt_date,
        :customer_id,
        :sales_rep_id,
        :ship_method,
        :revenue_account_id,
        :deposit_to_account_id,
        :memo,
        :metadata
      ]
    )
  end

  def update_input_schema do
    ProjectionSupport.update_input_json_schema(update_input())
  end
end
