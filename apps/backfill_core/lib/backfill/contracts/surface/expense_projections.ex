# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.ExpenseProjections do
  @moduledoc """
  Expense projection specs derived from the canonical expense contract.
  """

  alias Backfill.Contracts.Canonical.Expense, as: CanonicalExpenseContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :expense_api,
      CanonicalExpenseContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :amount,
        :currency,
        :tax_amount,
        :document_date,
        :effective_date,
        :expense_date,
        :status,
        :category,
        :description,
        :expense_account_id,
        :expense_account_code,
        :vendor_id,
        :vendor_name,
        :is_1099_eligible,
        :form_1099_type,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :payment_account_id,
        :lines,
        :dimensions,
        :metadata
      ],
      casing: :snake_case,
      rename: %{
        lines: :line_items
      }
    )
  end

  @doc """
  Flat projection for expense list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :expense_list_view,
      CanonicalExpenseContract,
      [
        :expense_date,
        :vendor_name,
        :description,
        :amount,
        :currency,
        :status,
        :category,
        :payment_method,
        :payment_method_type,
        :source_system
      ]
    )
  end

  @doc """
  Nested input projection for expense API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :expense_create_input,
      CanonicalExpenseContract,
      [
        :source_id,
        :amount,
        :currency,
        :tax_amount,
        :document_date,
        :effective_date,
        :expense_date,
        :status,
        :category,
        :description,
        :expense_account_id,
        :expense_account_code,
        :vendor_id,
        :vendor_name,
        :is_1099_eligible,
        :form_1099_type,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :payment_account_id,
        :lines,
        :dimensions,
        :metadata
      ],
      rename: %{source_id: :expense_id}
    )
  end

  @doc """
  JSON Schema for expense create inputs.

  `expense_id` is omitted from `required` because create flows generate one
  when callers do not provide it. `status` is omitted because MCP and API
  callers default it differently.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["expense_id", "status"]
    )
  end

  @doc """
  Nested input projection for expense update flows.
  """
  def update_input do
    ProjectionSupport.object_projection(
      :expense_update_input,
      CanonicalExpenseContract,
      [
        :amount,
        :currency,
        :tax_amount,
        :document_date,
        :effective_date,
        :expense_date,
        :category,
        :description,
        :vendor_id,
        :vendor_name,
        :expense_account_id,
        :expense_account_code,
        :is_1099_eligible,
        :form_1099_type,
        :payment_method,
        :payment_account_id,
        :metadata
      ]
    )
  end

  def update_input_schema do
    ProjectionSupport.update_input_json_schema(update_input())
  end
end
