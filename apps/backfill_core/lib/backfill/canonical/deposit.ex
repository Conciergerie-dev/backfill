# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Deposit.DepositLine do
  @moduledoc """
  Deposit line item representing an individual payment or receipt
  composing the deposit.

  For `source_document_type == "other"` lines, `account_id` is the GL posting
  account credited by the deposit policy. Payment and sales receipt lines use
  the `source_document_*` fields for source-document identity.
  """

  defstruct [
    :line_number,
    :line_key,
    :line_ref,
    :source_document_type,
    :source_document_id,
    :source_document_number,
    :amount,
    :currency,
    :account_id,
    :account_code,
    :customer_id,
    :description,
    :payment_method,
    :check_number,
    :reference_number,
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          line_number: integer() | nil,
          line_key: String.t() | nil,
          line_ref: String.t() | nil,
          source_document_type: String.t() | nil,
          source_document_id: String.t() | nil,
          source_document_number: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t() | nil,
          account_id: String.t() | nil,
          account_code: String.t() | nil,
          customer_id: String.t() | nil,
          description: String.t() | nil,
          payment_method: String.t() | nil,
          check_number: String.t() | nil,
          reference_number: String.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end

defmodule Backfill.Canonical.Deposit do
  @moduledoc """
  Canonical representation for deposits.

  A Deposit groups multiple received Payments/SalesReceipts into a single
  bank deposit. When multiple checks are deposited at the bank, the bank
  sees one transaction — the Deposit captures which individual payments
  compose that total.
  """

  alias Backfill.Canonical.Deposit.DepositLine
  alias Backfill.Canonical.Document, as: CanonicalDoc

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
    :currency,
    :total_amount,
    :deposit_date,
    :memo,

    # Bank account
    :deposit_to_account_id,
    :deposit_to_account_code,

    # Cash back (QBO feature)
    :cashback_amount,
    :cashback_account_id,
    :cashback_memo,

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
          currency: String.t() | nil,
          total_amount: Decimal.t() | nil,
          deposit_date: Date.t() | nil,
          memo: String.t() | nil,
          deposit_to_account_id: String.t() | nil,
          deposit_to_account_code: String.t() | nil,
          cashback_amount: Decimal.t() | nil,
          cashback_account_id: String.t() | nil,
          cashback_memo: String.t() | nil,
          line_items: [DepositLine.t()],
          dimensions: map(),
          metadata: map()
        }

  @doc """
  Transforms a validated payload into the canonical deposit representation.
  """
  # The compatibility aliases and typed field conversions are intentionally one projection.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def from_payload(payload) do
    line_items =
      case {Map.get(payload, :line_items), Map.get(payload, :lines)} do
        {line_items, _lines} when is_list(line_items) and line_items != [] -> line_items
        {_line_items, lines} when is_list(lines) -> lines
        {line_items, _lines} when is_list(line_items) -> line_items
        _missing -> []
      end

    line_items =
      line_items
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> canonical_line(line, idx, payload.currency) end)

    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      subsidiary_id: Map.get(payload, :subsidiary_id),
      document_number: Map.get(payload, :document_number),
      status: payload.status || "pending",
      currency: payload.currency,
      total_amount: CanonicalDoc.parse_decimal(payload.total_amount),
      deposit_date: Map.get(payload, :deposit_date),
      memo: Map.get(payload, :memo),
      deposit_to_account_id: Map.get(payload, :deposit_to_account_id),
      deposit_to_account_code: Map.get(payload, :deposit_to_account_code),
      cashback_amount: CanonicalDoc.parse_decimal(Map.get(payload, :cashback_amount)),
      cashback_account_id: Map.get(payload, :cashback_account_id),
      cashback_memo: Map.get(payload, :cashback_memo),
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
    %DepositLine{
      line_number: idx,
      line_key: get_field(line, :line_key),
      line_ref: get_field(line, :line_ref),
      source_document_type: get_field(line, :source_document_type),
      source_document_id: get_field(line, :source_document_id),
      source_document_number: get_field(line, :source_document_number),
      amount: CanonicalDoc.parse_decimal(get_field(line, :amount, "0")),
      currency: currency,
      account_id: get_field(line, :account_id),
      account_code: get_field(line, :account_code),
      customer_id: get_field(line, :customer_id),
      description: get_field(line, :description),
      payment_method: get_field(line, :payment_method),
      check_number: get_field(line, :check_number),
      reference_number: get_field(line, :reference_number),
      dimensions: get_field(line, :dimensions, %{}),
      metadata: get_field(line, :metadata, %{})
    }
  end

  defp get_field(map, key, default \\ nil) do
    Map.get(map, key) || Map.get(map, to_string(key)) || default
  end
end
