# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.QuoteProjections do
  @moduledoc """
  Projection specs derived from the quote surface contract.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.Quote, as: QuoteContract

  @api_fields [
    :quote_id,
    :document_number,
    :customer_id,
    :customer_name,
    :status,
    :approval_status,
    :currency,
    :total_amount,
    :issued_at,
    :expires_at,
    :description,
    :source_system,
    :lines,
    :metadata
  ]

  @create_input_fields Enum.reject(
                         @api_fields,
                         &(&1 in [:quote_id, :approval_status, :source_system, :lines])
                       )

  def api do
    ProjectionSupport.object_projection(
      :quote_api,
      QuoteContract,
      @api_fields,
      casing: :snake_case
    )
  end

  def list_view do
    ProjectionSupport.object_projection(
      :quote_list_view,
      QuoteContract,
      [
        :quote_id,
        :document_number,
        :customer_name,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :issued_at,
        :expires_at,
        :source_system
      ]
    )
  end

  def create_input do
    ProjectionSupport.object_projection(
      :quote_create_input,
      QuoteContract,
      @create_input_fields
    )
  end

  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["quote_id"]
    )
  end
end
