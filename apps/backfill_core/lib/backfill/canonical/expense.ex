# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Expense.LineItem do
  @moduledoc """
  Expense line item.

  Expense-specific line item with categorization fields.
  """

  defstruct [
    :line_number,
    :line_key,
    :line_type,
    :detail,
    :description,
    :amount,
    :quantity,
    :class_id,
    :location_id,
    :tax_code,
    :tax_amount,
    :taxable_amount,
    :tax_rate,
    :tax_status,
    :tax_exempt_reason,
    :amount_includes_tax,
    :expense_account_id,
    :expense_account_code,
    tax_details: [],
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          line_number: integer() | nil,
          line_key: String.t() | nil,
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
          quantity: Decimal.t() | nil,
          class_id: String.t() | nil,
          location_id: String.t() | nil,
          tax_code: String.t() | nil,
          tax_amount: Decimal.t() | nil,
          taxable_amount: Decimal.t() | nil,
          tax_rate: Decimal.t() | nil,
          tax_status: String.t() | nil,
          tax_exempt_reason: String.t() | nil,
          amount_includes_tax: boolean() | nil,
          tax_details: [map()],
          expense_account_id: String.t() | nil,
          expense_account_code: String.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.Expense do
  @moduledoc """
  Canonical representation for expenses.

  Expenses are single-line financial documents representing business spend.
  Unlike invoices, they typically don't have multiple line items.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.Expense.LineItem
  alias Backfill.Canonical.PaymentMethodType

  @approval_statuses ~w(draft pending_approval approved rejected void)

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,

    # Core fields
    :amount,
    :currency,
    :tax_amount,
    :approval_status,
    :document_date,
    :effective_date,
    :expense_date,
    :status,
    :transaction_type,

    # Categorization
    :category,
    :description,
    :memo,
    :expense_account_id,
    :expense_account_code,

    # Vendor
    :vendor_id,
    :vendor_name,
    :is_1099_eligible,
    :form_1099_type,

    # Payment
    :payment_method,
    :payment_method_type,
    :payment_method_details,
    :payment_account_id,

    # Embedded structures
    line_items: [],

    # Metadata
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          subsidiary_id: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t() | nil,
          tax_amount: Decimal.t() | nil,
          approval_status: String.t() | nil,
          document_date: Date.t() | DateTime.t() | nil,
          effective_date: Date.t() | DateTime.t() | nil,
          expense_date: Date.t() | DateTime.t() | nil,
          status: String.t() | nil,
          transaction_type: String.t() | nil,
          category: String.t() | nil,
          description: String.t() | nil,
          memo: String.t() | nil,
          expense_account_id: String.t() | nil,
          expense_account_code: String.t() | nil,
          vendor_id: String.t() | nil,
          vendor_name: String.t() | nil,
          is_1099_eligible: boolean(),
          form_1099_type: String.t() | nil,
          payment_method: String.t() | nil,
          payment_method_type: String.t() | nil,
          payment_method_details: map(),
          payment_account_id: String.t() | nil,
          line_items: [LineItem.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical expense representation.
  """
  def from_payload(payload) do
    line_items =
      [Map.get(payload, :line_items), Map.get(payload, :lines)]
      |> Enum.find([], &(is_list(&1) and &1 != []))
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx) end)

    status = Map.get(payload, :status) || "approved"
    raw_approval_status = Enum.find([Map.get(payload, :approval_status), status], & &1)

    approval_status =
      Enum.find(@approval_statuses, "approved", &(&1 == to_string(raw_approval_status)))

    document_date = Map.get(payload, :document_date) || payload.expense_date
    effective_date = Map.get(payload, :effective_date) || document_date

    %__MODULE__{
      id: payload.expense_id,
      source_id: Map.get(payload, :source_id, payload.expense_id),
      source_system: payload.source_system || "api",
      connection_id: Map.get(payload, :connection_id),
      subsidiary_id: Map.get(payload, :subsidiary_id),
      amount: CanonicalDoc.parse_decimal(payload.amount),
      currency: payload.currency,
      tax_amount: CanonicalDoc.parse_decimal(Map.get(payload, :tax_amount)),
      approval_status: approval_status,
      document_date: document_date,
      effective_date: effective_date,
      expense_date: payload.expense_date,
      status: status,
      transaction_type: Map.get(payload, :transaction_type),
      category: Map.get(payload, :category),
      description: Map.get(payload, :description),
      memo: Map.get(payload, :memo),
      expense_account_id: Map.get(payload, :expense_account_id),
      expense_account_code: Map.get(payload, :expense_account_code),
      vendor_id: Map.get(payload, :vendor_id),
      vendor_name: Map.get(payload, :vendor_name),
      is_1099_eligible: Map.get(payload, :is_1099_eligible, false),
      form_1099_type: Map.get(payload, :form_1099_type),
      payment_method: Map.get(payload, :payment_method),
      payment_method_type: PaymentMethodType.from_payload(payload),
      payment_method_details: Map.get(payload, :payment_method_details, %{}) || %{},
      payment_account_id: Map.get(payload, :payment_account_id),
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
    |> Map.update!(:line_items, fn items ->
      Enum.map(items, &Map.from_struct/1)
    end)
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
    line_type = normalize_line_type(get_field(line, :line_type) || "line_item")

    %LineItem{
      line_number: idx,
      line_key: get_field(line, :line_key),
      line_type: line_type,
      detail: CanonicalDoc.line_detail(line, line_type),
      description: get_field(line, :description),
      amount: CanonicalDoc.parse_decimal(get_field(line, :amount, "0")),
      quantity: CanonicalDoc.parse_decimal(get_field(line, :quantity, 1)),
      class_id: get_field(line, :class_id),
      location_id: get_field(line, :location_id),
      tax_code: get_field(line, :tax_code),
      tax_amount: CanonicalDoc.parse_decimal(get_field(line, :tax_amount)),
      taxable_amount: CanonicalDoc.parse_decimal(get_field(line, :taxable_amount)),
      tax_rate: CanonicalDoc.parse_decimal(get_field(line, :tax_rate)),
      tax_status: get_field(line, :tax_status),
      tax_exempt_reason: get_field(line, :tax_exempt_reason),
      amount_includes_tax: get_field(line, :amount_includes_tax, false),
      tax_details: CanonicalDoc.normalize_tax_details(get_field(line, :tax_details, [])),
      expense_account_id: get_field(line, :expense_account_id),
      expense_account_code: get_field(line, :expense_account_code),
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
  defp normalize_line_type("line_item"), do: :product
  defp normalize_line_type(_type), do: nil

  defp get_field(map, key, default \\ nil) do
    Map.get(map, key) || Map.get(map, to_string(key)) || default
  end
end
