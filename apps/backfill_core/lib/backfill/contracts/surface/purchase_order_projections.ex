# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.PurchaseOrderProjections do
  @moduledoc """
  Projection specs derived from the purchase order surface contract.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.PurchaseOrder, as: PurchaseOrderContract

  @api_fields [
    :po_id,
    :document_number,
    :vendor_id,
    :vendor_name,
    :approval_status,
    :currency,
    :total_amount,
    :issued_at,
    :expected_date,
    :description,
    :source_system,
    :lines,
    :metadata
  ]

  @create_input_fields Enum.reject(@api_fields, &(&1 in [:po_id, :source_system, :lines]))

  def api do
    ProjectionSupport.object_projection(
      :purchase_order_api,
      PurchaseOrderContract,
      @api_fields,
      casing: :snake_case
    )
  end

  def list_view do
    ProjectionSupport.object_projection(
      :purchase_order_list_view,
      PurchaseOrderContract,
      [
        :po_id,
        :document_number,
        :vendor_name,
        :approval_status,
        :currency,
        :total_amount,
        :issued_at,
        :expected_date,
        :source_system
      ]
    )
  end

  def create_input do
    ProjectionSupport.object_projection(
      :purchase_order_create_input,
      PurchaseOrderContract,
      @create_input_fields
    )
  end

  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["po_id"]
    )
  end
end
