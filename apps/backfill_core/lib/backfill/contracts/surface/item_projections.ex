# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.ItemProjections do
  @moduledoc """
  Item/product projection specs derived from the canonical item contract.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.Item, as: ItemContract

  @api_fields [
    :product_id,
    :connection_id,
    :name,
    :description,
    :sku,
    :active,
    :type,
    :unit_label,
    :is_sold,
    :is_purchased,
    :track_inventory,
    :unit_price,
    :purchase_cost,
    :quantity_on_hand,
    :reorder_point,
    :revenue_account_id,
    :expense_account_id,
    :asset_account_id,
    :cogs_account_id,
    :preferred_vendor_id,
    :class_id,
    :subsidiary_id,
    :locations,
    :source_system,
    :metadata
  ]

  @create_input_fields Enum.reject(@api_fields, &(&1 == :source_system))

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :item_api,
      ItemContract,
      @api_fields,
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for item list, dataset, and export consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :item_list_view,
      ItemContract,
      [
        :product_id,
        :name,
        :sku,
        :type,
        :unit_price,
        :preferred_vendor_id,
        :class_id,
        :subsidiary_id,
        :locations,
        :source_system,
        :active
      ],
      rename: %{
        type: :item_type
      }
    )
  end

  @doc """
  Nested input projection for API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :item_create_input,
      ItemContract,
      @create_input_fields
    )
  end

  @doc """
  JSON Schema for item create inputs.

  `product_id` is omitted from `required` because create flows generate one when
  callers do not provide it.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["product_id"]
    )
  end
end
