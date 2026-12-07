# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Warning.StructFieldAmount

defmodule Backfill.Canonical.RefundReceipt.LineItem do
  @moduledoc """
  Refund Receipt line item.

  Extends the base line item fields with refund receipt-specific fields.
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
    :account_id,
    :account_code,
    :tax_code,
    :tax_amount,
    :taxable_amount,
    :tax_rate,
    :tax_status,
    :tax_exempt_reason,
    :discount_amount,

    # RefundReceipt-specific extensions
    :payment_line_ref,
    :charge_line_ref,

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
          account_id: String.t() | nil,
          account_code: String.t() | nil,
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
          payment_line_ref: String.t() | nil,
          charge_line_ref: String.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.RefundReceipt do
  @moduledoc """
  Canonical representation for refund receipts.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.RefundReceipt.LineItem

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,

    # Core fields
    :document_number,
    :status,
    :reason,
    :memo,
    :refund_method,
    :currency,
    :total_amount,
    :subtotal,
    :tax_amount,
    :discount_amount,
    :document_date,
    :effective_date,
    :refund_date,

    # Relationships (using canonical IDs)
    :customer_id,
    :payment_id,
    :original_payment_currency,
    :charge_id,
    :deposit_to_account_id,
    :credit_memo_id,
    :balance_transaction_id,
    :fee_amount,
    :net_amount,
    :fee_details,
    :source_currency,
    :settlement_currency,
    :exchange_rate,
    :source_metadata,
    :billing_address,
    :shipping_address,
    :billing_state,
    :billing_country_code,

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
          status: String.t() | nil,
          reason: String.t() | nil,
          memo: String.t() | nil,
          refund_method: String.t() | nil,
          currency: String.t() | nil,
          total_amount: Decimal.t() | nil,
          subtotal: Decimal.t() | nil,
          tax_amount: Decimal.t() | nil,
          discount_amount: Decimal.t() | nil,
          document_date: Date.t() | nil,
          effective_date: Date.t() | nil,
          refund_date: DateTime.t() | nil,
          customer_id: String.t() | nil,
          payment_id: String.t() | nil,
          original_payment_currency: String.t() | nil,
          charge_id: String.t() | nil,
          deposit_to_account_id: String.t() | nil,
          credit_memo_id: String.t() | nil,
          balance_transaction_id: String.t() | nil,
          fee_amount: Decimal.t() | nil,
          net_amount: Decimal.t() | nil,
          fee_details: [map()],
          source_currency: String.t() | nil,
          settlement_currency: String.t() | nil,
          exchange_rate: Decimal.t() | nil,
          source_metadata: map(),
          billing_address: map() | nil,
          shipping_address: map() | nil,
          billing_state: String.t() | nil,
          billing_country_code: String.t() | nil,
          line_items: [LineItem.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical refund receipt representation.
  """
  def from_payload(payload) do
    line_items =
      [Map.get(payload, :lines, []), Map.get(payload, :line_items, [])]
      |> Enum.find([], &(is_list(&1) and &1 != []))
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx, payload.currency) end)

    document_date =
      Map.get(payload, :document_date) ||
        if match?(%DateTime{}, payload.refund_date) do
          DateTime.to_date(payload.refund_date)
        else
          payload.refund_date
        end

    effective_date = Map.get(payload, :effective_date) || document_date

    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      subsidiary_id: Map.get(payload, :subsidiary_id),
      document_number: Map.get(payload, :document_number),
      customer_id: payload.customer_id,
      payment_id: Map.get(payload, :payment_id),
      original_payment_currency: Map.get(payload, :original_payment_currency),
      charge_id: Map.get(payload, :charge_id),
      deposit_to_account_id: Map.get(payload, :deposit_to_account_id),
      credit_memo_id: Map.get(payload, :credit_memo_id),
      status: payload.status || "succeeded",
      reason: Map.get(payload, :reason),
      memo: Map.get(payload, :memo),
      refund_method: Map.get(payload, :refund_method),
      currency: payload.currency,
      total_amount: CanonicalDoc.parse_decimal(payload.total_amount),
      subtotal: parse_optional_decimal(payload, :subtotal),
      tax_amount: parse_optional_decimal(payload, :tax_amount),
      discount_amount: parse_optional_decimal(payload, :discount_amount),
      document_date: document_date,
      effective_date: effective_date,
      refund_date: payload.refund_date,
      billing_address: Map.get(payload, :billing_address),
      shipping_address: Map.get(payload, :shipping_address),
      billing_state: Map.get(payload, :billing_state),
      billing_country_code: Map.get(payload, :billing_country_code),
      line_items: line_items,
      dimensions: Map.get(payload, :dimensions, %{}) || %{},
      metadata: payload.metadata || %{}
    }
    |> struct(settlement_fields(payload))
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
      account_id: get_field(line, :account_id),
      account_code: get_field(line, :account_code),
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
      payment_line_ref: get_field(line, :payment_line_ref),
      charge_line_ref: get_field(line, :charge_line_ref),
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

  defp settlement_fields(payload) do
    %{
      balance_transaction_id: Map.get(payload, :balance_transaction_id),
      fee_amount: parse_optional_decimal(payload, :fee_amount),
      net_amount: parse_optional_decimal(payload, :net_amount),
      fee_details: Map.get(payload, :fee_details, []) || [],
      source_currency: Map.get(payload, :source_currency),
      settlement_currency: Map.get(payload, :settlement_currency),
      exchange_rate: parse_optional_decimal(payload, :exchange_rate),
      source_metadata: Map.get(payload, :source_metadata, %{}) || %{}
    }
  end

  defp parse_optional_decimal(payload, key) do
    case Map.get(payload, key) do
      nil -> nil
      %Decimal{} = value -> value
      value -> CanonicalDoc.parse_decimal(value)
    end
  end
end
