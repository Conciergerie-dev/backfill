# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.VendorBill.LineItem do
  @moduledoc """
  Vendor Bill line item.

  Extends the base line item fields with vendor bill-specific fields.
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

    # VendorBill-specific extensions
    :account_id,
    :account_code,
    :billable,
    :customer_id,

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
          account_id: String.t() | nil,
          account_code: String.t() | nil,
          billable: boolean() | nil,
          customer_id: String.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.VendorBill do
  @moduledoc """
  Canonical representation for vendor bills (AP Invoices).
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.VendorBill.LineItem

  # VendorBill mirrors the provider-neutral payable contract; grouping these
  # fields into nested structs would break established connector payloads.
  # credo:disable-for-next-line Credo.Check.Warning.StructFieldAmount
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
    :approval_status,
    :payment_status,
    :submitted_at,
    :approved_at,
    :approved_by,
    :memo,
    :currency,
    :total_amount,
    :subtotal,
    :tax_amount,
    :discount_amount,
    :amount_paid,
    :amount_remaining,
    :document_date,
    :effective_date,
    :bill_date,
    :due_date,
    :paid_date,

    # Relationships (using canonical IDs)
    :vendor_id,
    :purchase_order_id,
    :is_1099_eligible,
    :form_1099_type,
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
          approval_status: String.t() | nil,
          payment_status: String.t() | nil,
          submitted_at: DateTime.t() | nil,
          approved_at: DateTime.t() | nil,
          approved_by: String.t() | nil,
          memo: String.t() | nil,
          currency: String.t() | nil,
          total_amount: Decimal.t() | nil,
          subtotal: Decimal.t() | nil,
          tax_amount: Decimal.t() | nil,
          discount_amount: Decimal.t() | nil,
          amount_paid: Decimal.t() | nil,
          amount_remaining: Decimal.t() | nil,
          document_date: Date.t() | nil,
          effective_date: Date.t() | nil,
          bill_date: Date.t() | nil,
          due_date: Date.t() | nil,
          paid_date: Date.t() | nil,
          vendor_id: String.t() | nil,
          purchase_order_id: String.t() | nil,
          is_1099_eligible: boolean(),
          form_1099_type: String.t() | nil,
          billing_address: map() | nil,
          shipping_address: map() | nil,
          billing_state: String.t() | nil,
          billing_country_code: String.t() | nil,
          line_items: [LineItem.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical vendor bill representation.
  """
  def from_payload(payload) do
    line_items =
      payload
      |> Map.get(:lines, [])
      |> List.wrap()
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx, payload.currency) end)

    status = normalize_status(Map.get(payload, :status) || Map.get(payload, :approval_status))
    approval_status = normalize_status(Map.get(payload, :approval_status) || status)
    document_date = Map.get(payload, :document_date) || payload.bill_date
    effective_date = Map.get(payload, :effective_date) || document_date
    total_amount = CanonicalDoc.parse_decimal(payload.total_amount)
    amount_paid = CanonicalDoc.parse_decimal(Map.get(payload, :amount_paid))

    amount_remaining =
      CanonicalDoc.parse_decimal(
        Map.get(payload, :amount_remaining) || Decimal.sub(total_amount, amount_paid)
      )

    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      subsidiary_id: Map.get(payload, :subsidiary_id),
      vendor_id: payload.vendor_id,
      purchase_order_id: Map.get(payload, :purchase_order_id),
      document_number: Map.get(payload, :document_number),
      status: status,
      approval_status: approval_status,
      payment_status: Map.get(payload, :payment_status),
      submitted_at: Map.get(payload, :submitted_at),
      approved_at: Map.get(payload, :approved_at),
      approved_by: Map.get(payload, :approved_by),
      memo: Map.get(payload, :memo),
      currency: payload.currency,
      total_amount: total_amount,
      subtotal: CanonicalDoc.parse_decimal(Map.get(payload, :subtotal)),
      tax_amount: CanonicalDoc.parse_decimal(Map.get(payload, :tax_amount)),
      discount_amount: CanonicalDoc.parse_decimal(Map.get(payload, :discount_amount)),
      amount_paid: amount_paid,
      amount_remaining: amount_remaining,
      document_date: document_date,
      effective_date: effective_date,
      bill_date: payload.bill_date,
      due_date: Map.get(payload, :due_date),
      paid_date: Map.get(payload, :paid_date),
      is_1099_eligible: Map.get(payload, :is_1099_eligible, false),
      form_1099_type: Map.get(payload, :form_1099_type),
      billing_address: Map.get(payload, :billing_address),
      shipping_address: Map.get(payload, :shipping_address),
      billing_state: Map.get(payload, :billing_state),
      billing_country_code: Map.get(payload, :billing_country_code),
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
      account_id: get_field(line, :account_id),
      account_code: get_field(line, :account_code),
      billable: get_field(line, :billable),
      customer_id: get_field(line, :customer_id),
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

  defp normalize_status(nil), do: "draft"
  defp normalize_status("draft"), do: "draft"
  defp normalize_status("pending"), do: "pending_approval"
  defp normalize_status("pending_approval"), do: "pending_approval"
  defp normalize_status("void"), do: "void"
  defp normalize_status("rejected"), do: "rejected"
  defp normalize_status(_), do: "approved"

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
end
