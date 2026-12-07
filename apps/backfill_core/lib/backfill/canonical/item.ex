# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Item do
  @moduledoc """
  Runtime canonical representation for items.

  This module normalizes inbound item/product payloads into a stable internal
  shape and serializes them back into the contract-facing item document map.

  `product_id` remains the compatibility field name for source systems and
  existing line-item references. The canonical object name is Item.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Contracts.ItemTypeNormalizer
  alias Backfill.Contracts.Surface.Item, as: ItemContract

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,

    # Core fields
    :name,
    :description,
    :sku,
    :active,
    :type,
    :unit_label,

    # Sales / purchase / inventory flags
    :is_sold,
    :is_purchased,
    :track_inventory,

    # Pricing
    :unit_price,
    :purchase_cost,

    # Account references
    :revenue_account_id,
    :expense_account_id,
    :asset_account_id,
    :cogs_account_id,
    :preferred_vendor_id,
    :class_id,
    :subsidiary_id,

    # Inventory values
    :quantity_on_hand,
    :reorder_point,
    :locations,
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          name: String.t() | nil,
          description: String.t() | nil,
          sku: String.t() | nil,
          active: boolean() | nil,
          type: String.t() | nil,
          unit_label: String.t() | nil,
          is_sold: boolean() | nil,
          is_purchased: boolean() | nil,
          track_inventory: boolean() | nil,
          unit_price: Decimal.t() | nil,
          purchase_cost: Decimal.t() | nil,
          revenue_account_id: String.t() | nil,
          expense_account_id: String.t() | nil,
          asset_account_id: String.t() | nil,
          cogs_account_id: String.t() | nil,
          preferred_vendor_id: String.t() | nil,
          class_id: String.t() | nil,
          subsidiary_id: String.t() | nil,
          quantity_on_hand: Decimal.t() | nil,
          reorder_point: Decimal.t() | nil,
          locations: [map()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload into the canonical item representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      name: payload.name,
      description: Map.get(payload, :description),
      sku: Map.get(payload, :sku),
      active: Map.get(payload, :active, true),
      type: ItemTypeNormalizer.contract_string(Map.get(payload, :type, "service")),
      unit_label: Map.get(payload, :unit_label),
      is_sold: Map.get(payload, :is_sold, true),
      is_purchased: Map.get(payload, :is_purchased, false),
      track_inventory: Map.get(payload, :track_inventory) || Map.get(payload, :track_quantity),
      unit_price:
        parse_optional_decimal(payload, :unit_price) ||
          parse_optional_decimal(payload, :default_price),
      purchase_cost:
        parse_optional_decimal(payload, :purchase_cost) ||
          parse_optional_decimal(payload, :cost),
      revenue_account_id: Map.get(payload, :revenue_account_id),
      expense_account_id: Map.get(payload, :expense_account_id),
      asset_account_id:
        Map.get(payload, :asset_account_id) || Map.get(payload, :inventory_account_id),
      cogs_account_id: Map.get(payload, :cogs_account_id),
      preferred_vendor_id: Map.get(payload, :preferred_vendor_id),
      class_id: Map.get(payload, :class_id),
      subsidiary_id: Map.get(payload, :subsidiary_id),
      quantity_on_hand: parse_optional_decimal(payload, :quantity_on_hand),
      reorder_point: parse_optional_decimal(payload, :reorder_point),
      locations: Map.get(payload, :locations) || [],
      dimensions: Map.get(payload, :dimensions, %{}) || %{},
      metadata: payload.metadata || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization
  friendly map aligned to the item contract.
  """
  def to_map(%__MODULE__{} = canonical) do
    serialized = CanonicalDoc.to_serializable_map(canonical)

    ItemContract.fields()
    |> Enum.reduce(%{}, fn field, acc ->
      key = Atom.to_string(field.name)
      value = Map.get(serialized, key) || field_source_value(serialized, field.source)

      if is_nil(value) do
        acc
      else
        Map.put(acc, key, value)
      end
    end)
  end

  defp parse_optional_decimal(payload, key) do
    case Map.get(payload, key) do
      nil -> nil
      value -> CanonicalDoc.parse_decimal(value)
    end
  end

  defp field_source_value(_serialized, nil), do: nil

  defp field_source_value(serialized, source) when is_atom(source) do
    Map.get(serialized, Atom.to_string(source))
  end
end
