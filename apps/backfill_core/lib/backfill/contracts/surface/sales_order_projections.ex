# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.SalesOrderProjections do
  @moduledoc """
  Projection specs derived from the sales order contract for list and dataset surfaces.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.SalesOrder, as: SalesOrderContract

  @api_fields [
    :sales_order_id,
    :document_number,
    :customer_id,
    :customer_name,
    :status,
    :approval_status,
    :currency,
    :total_amount,
    :issued_at,
    :source_system,
    :lines,
    :metadata
  ]

  @create_input_fields Enum.reject(
                         @api_fields,
                         &(&1 in [:customer_name, :approval_status, :source_system, :lines])
                       )

  def api do
    ProjectionSupport.object_projection(
      :sales_order_api,
      SalesOrderContract,
      @api_fields,
      casing: :snake_case
    )
  end

  def list_view do
    ProjectionSupport.object_projection(
      :sales_order_list_view,
      SalesOrderContract,
      [
        :sales_order_id,
        :document_number,
        :customer_id,
        :customer_name,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :issued_at,
        :source_system
      ]
    )
  end

  def create_input do
    ProjectionSupport.object_projection(
      :sales_order_create_input,
      SalesOrderContract,
      @create_input_fields
    )
  end

  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["sales_order_id"]
    )
  end
end
