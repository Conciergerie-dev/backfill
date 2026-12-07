# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Product do
  @moduledoc """
  Validates incoming product payloads.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :product_id,
      :source_id,
      :connection_id,
      :source_system,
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
      :metadata
    ],
    required: [:product_id, :name],
    default_source_from: :product_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:product_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:name, :string)
    field(:description, :string)
    field(:sku, :string)
    field(:active, :boolean, default: true)
    field(:type, :string)
    field(:unit_label, :string)
    field(:is_sold, :boolean, default: true)
    field(:is_purchased, :boolean, default: false)
    field(:track_inventory, :boolean, default: false)
    field(:unit_price, :decimal)
    field(:purchase_cost, :decimal)
    field(:quantity_on_hand, :decimal)
    field(:reorder_point, :decimal)
    field(:revenue_account_id, :string)
    field(:expense_account_id, :string)
    field(:asset_account_id, :string)
    field(:cogs_account_id, :string)
    field(:preferred_vendor_id, :string)
    field(:class_id, :string)
    field(:subsidiary_id, :string)
    field(:locations, {:array, :map}, default: [])
    field(:metadata, :map, default: %{})
  end
end
