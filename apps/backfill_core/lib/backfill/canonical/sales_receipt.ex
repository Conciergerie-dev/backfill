# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Warning.StructFieldAmount

defmodule Backfill.Canonical.SalesReceipt.LineItem do
  @moduledoc """
  Sales Receipt line item.

  Extends the base line item fields with sales receipt-specific fields.
  All base fields from Shared.LineItem are copied explicitly.
  """

  defstruct [
    # Base fields (copied explicitly from Shared.LineItem)
    :line_number,
    :line_key,
    :line_ref,
    :line_type,
    :detail,
    :description,
    :amount,
    :currency,
    :quantity,
    :unit_amount,
    :sku,
    :product_id,
    :class_id,
    :location_id,
    :tax_code,
    :tax_amount,
    :taxable_amount,
    :tax_rate,
    :tax_status,
    :tax_exempt_reason,
    :discount_amount,
    :account_id,
    :account_code,

    # Fields with defaults (must come last)
    amount_includes_tax: false,
    tax_details: [],
    product: %{},
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          line_number: integer() | nil,
          line_key: String.t() | nil,
          line_ref: String.t() | nil,
          line_type:
            :product
            | :service
            | :discount
            | :tax
            | :shipping
            | :subtotal
            | :description_only
            | nil,
          detail: Backfill.Canonical.Shared.LineItemDetail.detail() | nil,
          description: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t() | nil,
          quantity: Decimal.t() | nil,
          unit_amount: Decimal.t() | nil,
          sku: String.t() | nil,
          product_id: String.t() | nil,
          class_id: String.t() | nil,
          location_id: String.t() | nil,
          tax_code: String.t() | nil,
          tax_amount: Decimal.t() | nil,
          taxable_amount: Decimal.t() | nil,
          tax_rate: Decimal.t() | nil,
          tax_status: String.t() | nil,
          tax_exempt_reason: String.t() | nil,
          discount_amount: Decimal.t() | nil,
          account_id: String.t() | nil,
          account_code: String.t() | nil,
          amount_includes_tax: boolean(),
          tax_details: [map()],
          product: map(),
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.SalesReceipt do
  @moduledoc """
  Canonical representation for sales receipts.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.SalesReceipt.LineItem
  alias Decimal, as: D

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,

    # Core fields
    :document_number,
    :receipt_number,
    :status,
    :approval_status,
    :submitted_at,
    :approved_at,
    :approved_by,
    :currency,
    :amount,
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
    :memo,
    :category,

    # Relationships (using canonical IDs)
    :customer_id,
    :customer_name,
    :revenue_account_id,
    :revenue_account_code,
    :deposit_to_account_id,
    :bank_transaction_id,
    :location_id,
    :register_id,

    # Deprecated field (use deposit_to_account_id instead)
    :deposit_to_account_code,

    # Embedded structures
    line_items: [],
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          subsidiary_id: String.t() | nil,
          document_number: String.t() | nil,
          receipt_number: String.t() | nil,
          status: String.t() | nil,
          approval_status: String.t() | nil,
          submitted_at: DateTime.t() | nil,
          approved_at: DateTime.t() | nil,
          approved_by: String.t() | nil,
          currency: String.t() | nil,
          amount: Decimal.t() | nil,
          total_amount: Decimal.t() | nil,
          subtotal: Decimal.t() | nil,
          tax_amount: Decimal.t() | nil,
          discount_amount: Decimal.t() | nil,
          payment_method: String.t() | nil,
          document_date: Date.t() | nil,
          effective_date: Date.t() | nil,
          receipt_date: Date.t() | nil,
          sales_rep_id: String.t() | nil,
          ship_method: String.t() | nil,
          memo: String.t() | nil,
          category: String.t() | nil,
          customer_id: String.t() | nil,
          customer_name: String.t() | nil,
          revenue_account_id: String.t() | nil,
          revenue_account_code: String.t() | nil,
          deposit_to_account_id: String.t() | nil,
          bank_transaction_id: String.t() | nil,
          location_id: String.t() | nil,
          register_id: String.t() | nil,
          deposit_to_account_code: String.t() | nil,
          line_items: [LineItem.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical sales receipt representation.
  """
  def from_payload(payload) do
    line_items = build_line_items(payload)

    rollups =
      line_items
      |> compute_rollups(payload.total_amount)
      |> put_explicit_rollups(payload)

    document_date = Map.get(payload, :document_date) || payload.receipt_date

    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      subsidiary_id: Map.get(payload, :subsidiary_id),
      receipt_number: Map.get(payload, :receipt_number),
      document_number: Map.get(payload, :document_number),
      customer_id: payload.customer_id,
      customer_name: Map.get(payload, :customer_name),
      status: payload.status || "closed",
      approval_status: Map.get(payload, :approval_status),
      submitted_at: Map.get(payload, :submitted_at),
      approved_at: Map.get(payload, :approved_at),
      approved_by: Map.get(payload, :approved_by),
      currency: payload.currency,
      amount: CanonicalDoc.parse_decimal(Map.get(payload, :amount) || payload.total_amount),
      total_amount: CanonicalDoc.parse_decimal(payload.total_amount),
      subtotal: rollups.subtotal,
      tax_amount: rollups.tax,
      discount_amount: rollups.discounts,
      payment_method: Map.get(payload, :payment_method),
      document_date: document_date,
      effective_date: Map.get(payload, :effective_date) || document_date,
      receipt_date: payload.receipt_date,
      sales_rep_id: Map.get(payload, :sales_rep_id),
      ship_method: Map.get(payload, :ship_method),
      category: Map.get(payload, :category),
      revenue_account_id: Map.get(payload, :revenue_account_id),
      revenue_account_code: Map.get(payload, :revenue_account_code),
      deposit_to_account_id: Map.get(payload, :deposit_to_account_id),
      bank_transaction_id: Map.get(payload, :bank_transaction_id),
      deposit_to_account_code: Map.get(payload, :deposit_to_account_code),
      location_id: Map.get(payload, :location_id),
      register_id: Map.get(payload, :register_id),
      memo: Map.get(payload, :memo),
      line_items: line_items,
      dimensions: Map.get(payload, :dimensions, %{}) || %{},
      metadata: payload.metadata || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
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

  defp build_line_items(payload) do
    [Map.get(payload, :lines, []), Map.get(payload, :line_items, [])]
    |> Enum.find([], &(is_list(&1) and &1 != []))
    |> Enum.with_index(1)
    |> Enum.map(fn {item, idx} -> build_line_item(item, idx, payload.currency) end)
  end

  defp build_line_item(item, idx, currency) do
    %LineItem{
      line_number: idx,
      line_key: CanonicalDoc.get_field(item, :line_key),
      line_ref: CanonicalDoc.get_field(item, :line_ref),
      line_type: normalize_line_type(CanonicalDoc.get_field(item, :line_type)),
      detail:
        CanonicalDoc.line_detail(
          item,
          normalize_line_type(CanonicalDoc.get_field(item, :line_type))
        ),
      description: CanonicalDoc.get_field(item, :description),
      amount: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :amount)),
      currency: currency,
      quantity: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :quantity, 1)),
      unit_amount: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :unit_amount)),
      sku: CanonicalDoc.get_field(item, :sku),
      product_id: CanonicalDoc.get_field(item, :product_id),
      class_id: CanonicalDoc.get_field(item, :class_id),
      location_id: CanonicalDoc.get_field(item, :location_id),
      tax_code: CanonicalDoc.get_field(item, :tax_code),
      tax_amount: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :tax_amount)),
      taxable_amount: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :taxable_amount)),
      tax_rate: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :tax_rate)),
      tax_status: CanonicalDoc.get_field(item, :tax_status),
      tax_exempt_reason: CanonicalDoc.get_field(item, :tax_exempt_reason),
      discount_amount: CanonicalDoc.parse_decimal(CanonicalDoc.get_field(item, :discount_amount)),
      account_id: CanonicalDoc.get_field(item, :account_id),
      account_code: CanonicalDoc.get_field(item, :account_code),
      amount_includes_tax: CanonicalDoc.get_field(item, :amount_includes_tax, false),
      tax_details:
        CanonicalDoc.normalize_tax_details(CanonicalDoc.get_field(item, :tax_details, [])),
      product: CanonicalDoc.get_field(item, :product, %{}),
      dimensions: CanonicalDoc.get_field(item, :dimensions, %{}),
      metadata: CanonicalDoc.get_field(item, :metadata, %{})
    }
  end

  defp normalize_line_type(nil), do: nil
  defp normalize_line_type(type) when is_atom(type), do: type
  defp normalize_line_type("product"), do: :product
  defp normalize_line_type("service"), do: :service
  defp normalize_line_type("discount"), do: :discount
  defp normalize_line_type("tax"), do: :tax
  defp normalize_line_type("shipping"), do: :shipping
  defp normalize_line_type("subtotal"), do: :subtotal
  defp normalize_line_type("sub_total"), do: :subtotal
  defp normalize_line_type("description"), do: :description_only
  defp normalize_line_type("description_only"), do: :description_only
  defp normalize_line_type("line_item"), do: :product
  defp normalize_line_type(_), do: nil

  defp compute_rollups(line_items, total_amount) do
    {subtotal, tax, discounts} =
      Enum.reduce(line_items, {D.new(0), D.new(0), D.new(0)}, fn item,
                                                                 {subtotal, tax, discounts} ->
        amount = item.amount || D.new(0)

        case item.line_type do
          :tax -> {subtotal, D.add(tax, amount), discounts}
          :discount -> {subtotal, tax, D.add(discounts, amount)}
          :subtotal -> {subtotal, tax, discounts}
          :description_only -> {subtotal, tax, discounts}
          _ -> {D.add(subtotal, amount), tax, discounts}
        end
      end)

    total =
      total_amount ||
        subtotal
        |> D.sub(discounts)
        |> D.add(tax)

    %{
      subtotal: subtotal,
      tax: tax,
      discounts: discounts,
      total: CanonicalDoc.parse_decimal(total)
    }
  end

  defp put_explicit_rollups(rollups, %{source_system: source_system} = payload)
       when source_system in ["api", "mcp", "ui"] do
    Enum.reduce(
      [subtotal: :subtotal, tax_amount: :tax, discount_amount: :discounts],
      rollups,
      fn {payload_key, rollup_key}, acc ->
        case Map.get(payload, payload_key) do
          nil -> acc
          value -> Map.put(acc, rollup_key, CanonicalDoc.parse_decimal(value))
        end
      end
    )
  end

  defp put_explicit_rollups(rollups, _payload), do: rollups
end
