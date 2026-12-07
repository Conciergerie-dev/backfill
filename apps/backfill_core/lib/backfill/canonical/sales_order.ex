# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Warning.StructFieldAmount

defmodule Backfill.Canonical.SalesOrder.LineItem do
  @moduledoc """
  Sales Order line item.

  Extends the base line item fields with sales order-specific fields.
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

    # SalesOrder-specific extensions
    :quote_line_ref,
    :fulfillment_status,
    :fulfilled_quantity,
    :invoiced_quantity,
    :billing_period_start,
    :billing_period_end,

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
          amount_includes_tax: boolean(),
          tax_details: [map()],
          product: map(),
          quote_line_ref: String.t() | nil,
          fulfillment_status: String.t() | nil,
          fulfilled_quantity: Decimal.t() | nil,
          invoiced_quantity: Decimal.t() | nil,
          billing_period_start: DateTime.t() | nil,
          billing_period_end: DateTime.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.SalesOrder do
  @moduledoc """
  Canonical representation for sales orders.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.SalesOrder.LineItem

  @statuses ~w(draft open partially_fulfilled fulfilled partially_invoiced invoiced closed canceled void)

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,

    # Core fields
    :document_number,
    :order_type,
    :description,
    :memo,
    :status,
    :approval_status,
    :currency,
    :total_amount,
    :issued_at,
    :closed_at,
    :invoiced_at,
    :fulfilled_at,

    # Relationships (using canonical IDs)
    :customer_id,
    :subscription_id,
    :parent_order_id,

    # Contract fields
    :term_months,
    :term_start_date,
    :term_end_date,
    :renewal_type,
    :billing_schedule,
    :minimum_commitment,

    # Multi-currency fields
    :source_currency,
    :settlement_currency,
    :exchange_rate,

    # Embedded structures
    line_items: [],
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          subsidiary_id: String.t() | nil,
          document_number: String.t() | nil,
          order_type: String.t() | nil,
          description: String.t() | nil,
          memo: String.t() | nil,
          status: String.t() | nil,
          approval_status: String.t() | nil,
          currency: String.t() | nil,
          total_amount: Decimal.t() | nil,
          issued_at: DateTime.t() | nil,
          closed_at: DateTime.t() | nil,
          invoiced_at: DateTime.t() | nil,
          fulfilled_at: DateTime.t() | nil,
          customer_id: String.t() | nil,
          subscription_id: String.t() | nil,
          parent_order_id: String.t() | nil,
          term_months: integer() | nil,
          term_start_date: Date.t() | nil,
          term_end_date: Date.t() | nil,
          renewal_type: String.t() | nil,
          billing_schedule: String.t() | nil,
          minimum_commitment: Decimal.t() | nil,
          source_currency: String.t() | nil,
          settlement_currency: String.t() | nil,
          exchange_rate: Decimal.t() | nil,
          line_items: [LineItem.t()],
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical sales order representation.
  """
  def from_payload(payload) do
    line_items =
      payload
      |> Map.get(:lines, [])
      |> List.wrap()
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx, payload.currency) end)

    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      subsidiary_id: Map.get(payload, :subsidiary_id),
      document_number: Map.get(payload, :document_number),
      customer_id: payload.customer_id,
      subscription_id: Map.get(payload, :subscription_id),
      parent_order_id: Map.get(payload, :parent_order_id),
      order_type: Map.get(payload, :order_type),
      description: Map.get(payload, :description),
      memo: Map.get(payload, :memo),
      status: status_value(payload.status),
      approval_status: Map.get(payload, :approval_status),
      currency: payload.currency,
      total_amount: CanonicalDoc.parse_decimal(payload.total_amount),
      issued_at: payload.issued_at,
      closed_at: Map.get(payload, :closed_at),
      invoiced_at: Map.get(payload, :invoiced_at),
      fulfilled_at: Map.get(payload, :fulfilled_at),
      # Contract fields
      term_months: Map.get(payload, :term_months),
      term_start_date: Map.get(payload, :term_start_date),
      term_end_date: Map.get(payload, :term_end_date),
      renewal_type: Map.get(payload, :renewal_type),
      billing_schedule: Map.get(payload, :billing_schedule),
      minimum_commitment: parse_optional_decimal(payload, :minimum_commitment),
      # Multi-currency fields
      source_currency: Map.get(payload, :source_currency),
      settlement_currency: Map.get(payload, :settlement_currency),
      exchange_rate: parse_optional_decimal(payload, :exchange_rate),
      line_items: line_items,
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

  defp canonical_line(line, idx, currency) do
    amount = CanonicalDoc.parse_decimal(get_field(line, :amount, "0"))
    quantity = CanonicalDoc.parse_decimal(get_field(line, :quantity, 1))
    unit_amount = CanonicalDoc.parse_decimal(get_field(line, :unit_amount))

    %LineItem{
      line_number: idx,
      line_key: get_field(line, :line_key),
      line_ref: get_field(line, :line_ref),
      line_type: normalize_line_type(get_field(line, :line_type)),
      detail: CanonicalDoc.line_detail(line, normalize_line_type(get_field(line, :line_type))),
      description: get_field(line, :description),
      amount: amount,
      currency: currency,
      quantity: quantity,
      unit_amount: unit_amount,
      sku: get_field(line, :sku),
      product_id: get_field(line, :product_id),
      class_id: get_field(line, :class_id),
      location_id: get_field(line, :location_id),
      tax_code: get_field(line, :tax_code),
      tax_amount: CanonicalDoc.parse_decimal(get_field(line, :tax_amount)),
      taxable_amount: CanonicalDoc.parse_decimal(get_field(line, :taxable_amount)),
      tax_rate: CanonicalDoc.parse_decimal(get_field(line, :tax_rate)),
      tax_status: get_field(line, :tax_status),
      tax_exempt_reason: get_field(line, :tax_exempt_reason),
      discount_amount: CanonicalDoc.parse_decimal(get_field(line, :discount_amount)),
      amount_includes_tax: get_field(line, :amount_includes_tax, false),
      tax_details: CanonicalDoc.normalize_tax_details(get_field(line, :tax_details, [])),
      product: build_product_info(line),
      quote_line_ref: get_field(line, :quote_line_ref),
      fulfillment_status: get_field(line, :fulfillment_status),
      fulfilled_quantity: CanonicalDoc.parse_decimal(get_field(line, :fulfilled_quantity)),
      invoiced_quantity: CanonicalDoc.parse_decimal(get_field(line, :invoiced_quantity)),
      billing_period_start: get_field(line, :billing_period_start),
      billing_period_end: get_field(line, :billing_period_end),
      dimensions: get_field(line, :dimensions, %{}),
      metadata: get_field(line, :metadata, %{})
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
  defp normalize_line_type(_), do: nil

  defp build_product_info(line) do
    %{
      sku: get_field(line, :sku),
      name: get_field(line, :product_name),
      description: get_field(line, :description)
    }
  end

  defp get_field(map, key, default \\ nil) do
    Map.get(map, key) || Map.get(map, to_string(key)) || default
  end

  defp parse_optional_decimal(payload, key) do
    case Map.get(payload, key) do
      nil -> nil
      value -> CanonicalDoc.parse_decimal(value)
    end
  end

  defp status_value(nil), do: "draft"

  defp status_value(status) when is_atom(status) do
    status
    |> Atom.to_string()
    |> status_value()
  end

  defp status_value(status) when is_binary(status) do
    value =
      status
      |> String.downcase()
      |> String.replace(~r/[\s-]+/, "_")

    case value do
      "cancelled" -> "canceled"
      "voided" -> "void"
      value when value in @statuses -> value
      _ -> "open"
    end
  end

  defp status_value(_status), do: "draft"
end
