# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CreditMemoProjections do
  @moduledoc """
  Credit memo projection specs derived from the canonical credit memo contract.
  """

  alias Backfill.Contracts.Canonical.CreditMemo, as: CanonicalCreditMemoContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :credit_memo_api,
      CanonicalCreditMemoContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :document_number,
        :status,
        :approval_status,
        :reason_code,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :issued_at,
        :applied_at,
        :refunded_at,
        :customer_id,
        :invoice_id,
        :lines,
        :dimensions,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for credit memo list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :credit_memo_list_view,
      CanonicalCreditMemoContract,
      [
        :document_date,
        :effective_date,
        :issued_at,
        :document_number,
        :customer_id,
        :total_amount,
        :currency,
        :status,
        :approval_status,
        :source_system
      ],
      rename: %{
        customer_id: :customer
      }
    )
  end

  @doc """
  Flat line-row projection aligned to the current credit memo export surface.
  """
  def export_lines do
    ProjectionSupport.row_projection(
      :credit_memo_export_lines,
      CanonicalCreditMemoContract,
      :lines,
      [
        :source_id,
        :document_number,
        :customer_id,
        :invoice_id,
        :status,
        :currency,
        :total_amount,
        :issued_at,
        :source_system,
        :metadata,
        "lines.amount",
        "lines.description",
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
        source_id: :memo_id,
        "lines.amount": :line_amount,
        "lines.description": :line_description,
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
  Nested input projection for credit memo API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :credit_memo_create_input,
      CanonicalCreditMemoContract,
      [
        :source_id,
        :document_number,
        :status,
        :approval_status,
        :reason_code,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :issued_at,
        :customer_id,
        :invoice_id,
        :lines,
        :dimensions,
        :metadata
      ],
      rename: %{
        source_id: :memo_id
      }
    )
  end

  @doc """
  JSON Schema for credit memo create inputs.

  `memo_id` is omitted from `required` because create flows generate one when
  callers do not provide it.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["memo_id"]
    )
  end

  @doc """
  Nested input projection for credit memo update flows.
  """
  def update_input do
    ProjectionSupport.object_projection(
      :credit_memo_update_input,
      CanonicalCreditMemoContract,
      [
        :document_number,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :issued_at,
        :customer_id,
        :metadata
      ]
    )
  end

  def update_input_schema do
    ProjectionSupport.update_input_json_schema(update_input())
  end
end
