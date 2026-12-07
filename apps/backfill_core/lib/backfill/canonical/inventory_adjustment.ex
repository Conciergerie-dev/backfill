# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.InventoryAdjustment do
  @moduledoc """
  Canonical representation for inventory adjustments.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    # Identity fields
    :source_id,
    :connection_id,
    :adjustment_id,
    :source_system,
    :document_number,
    :adjustment_account_id,
    :total_amount,
    :currency,
    :subsidiary_id,
    :status,
    :adjustment_date,
    line_items: [],
    metadata: %{}
  ]

  def from_payload(payload) do
    line_items =
      [Map.get(payload, :lines, []), Map.get(payload, :line_items, [])]
      |> Enum.find([], &(is_list(&1) and &1 != []))
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx) end)

    %__MODULE__{
      source_id: payload.source_id || payload.adjustment_id,
      connection_id: Map.get(payload, :connection_id),
      adjustment_id: payload.adjustment_id,
      source_system: payload.source_system || "api",
      document_number: payload.document_number,
      adjustment_account_id: payload.adjustment_account_id,
      total_amount: total_amount(payload),
      currency: Map.get(payload, :currency),
      subsidiary_id: Map.get(payload, :subsidiary_id),
      status: payload.status || "posted",
      adjustment_date: payload.adjustment_date,
      line_items: line_items,
      metadata: payload.metadata || %{}
    }
  end

  def to_map(%__MODULE__{} = canonical) do
    canonical
    |> CanonicalDoc.to_serializable_map()
    |> rename_key("line_items", "lines")
  end

  defp rename_key(map, old_key, new_key) do
    case Map.pop(map, old_key) do
      {nil, map} -> map
      {value, map} -> Map.put(map, new_key, value)
    end
  end

  defp canonical_line(line, idx) do
    %{
      line_number: CanonicalDoc.get_field(line, :line_number, idx),
      line_ref: CanonicalDoc.get_field(line, :line_ref),
      product_id: CanonicalDoc.get_field(line, :product_id),
      sku: CanonicalDoc.get_field(line, :sku),
      description: CanonicalDoc.get_field(line, :description),
      quantity_before: decimal(line, :quantity_before),
      quantity_after: decimal(line, :quantity_after),
      quantity_adjusted: decimal(line, :quantity_adjusted),
      unit_cost: decimal(line, :unit_cost),
      amount: decimal(line, :amount),
      account_id: CanonicalDoc.get_field(line, :account_id),
      location_id: CanonicalDoc.get_field(line, :location_id),
      class_id: CanonicalDoc.get_field(line, :class_id),
      dimensions: CanonicalDoc.get_field(line, :dimensions, %{}),
      metadata: CanonicalDoc.get_field(line, :metadata, %{})
    }
  end

  defp total_amount(payload) do
    case Map.get(payload, :total_amount) do
      nil -> nil
      amount -> CanonicalDoc.parse_decimal(amount)
    end
  end

  defp decimal(line, key) do
    case CanonicalDoc.get_field(line, key) do
      nil -> nil
      value -> CanonicalDoc.parse_decimal(value)
    end
  end
end
