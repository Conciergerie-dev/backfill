# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# credo:disable-for-this-file Credo.Check.Warning.StructFieldAmount

defmodule Backfill.Canonical.Payment.Allocation do
  @moduledoc false

  defstruct [
    :allocation_id,
    :invoice_id,
    :amount,
    :allocated_at,
    :document_amount,
    :document_currency,
    :settlement_amount,
    :settlement_currency,
    :original_document_amount,
    :original_functional_carrying_amount,
    :previously_applied_document_amount,
    :previously_relieved_functional_amount,
    :historical_rate,
    :historical_rate_date,
    :historical_rate_source,
    :historical_rate_metadata,
    :operational_adjustments,
    :final_allocation
  ]
end

defmodule Backfill.Canonical.Payment do
  @moduledoc """
  Canonical representation for payments (receipts, refunds).
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.Payment.Allocation
  alias Backfill.Canonical.PaymentMethodType

  defstruct [
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,
    :amount,
    :currency,
    :status,
    :customer_id,
    :invoice_id,
    :payment_method,
    :payment_method_type,
    :payment_method_details,
    :reference_number,
    :memo,
    :deposit_to_account_id,
    :deposit_to_account_code,
    :fees,
    :balance_transaction_id,
    :fee_amount,
    :net_amount,
    :tax_amount,
    :fee_details,
    :settlement_payout_id,
    :source_currency,
    :settlement_currency,
    :exchange_rate,
    :occurred_at,
    :settled_at,
    allocations: [],
    dimensions: %{},
    source_metadata: %{},
    metadata: %{}
  ]

  @doc """
  Transforms a validated payload into the canonical payment representation.
  """
  def from_payload(payload) do
    allocations = build_allocations(payload)

    %__MODULE__{
      source_id: get_field(payload, :source_id, get_field(payload, :payment_id)),
      source_system: get_field(payload, :source_system, "api"),
      connection_id: get_field(payload, :connection_id),
      subsidiary_id: get_field(payload, :subsidiary_id),
      amount: CanonicalDoc.parse_decimal(get_field(payload, :amount)),
      currency: get_field(payload, :currency),
      status: get_field(payload, :status),
      customer_id: get_field(payload, :customer_id),
      invoice_id: invoice_id(payload, allocations),
      allocations: allocations,
      payment_method: get_field(payload, :payment_method),
      payment_method_type: PaymentMethodType.from_payload(payload),
      payment_method_details: get_field(payload, :payment_method_details, %{}),
      reference_number: get_field(payload, :reference_number),
      memo: get_field(payload, :memo),
      deposit_to_account_id:
        get_field(payload, :deposit_to_account_id, get_field(payload, :deposit_account_id)),
      deposit_to_account_code: get_field(payload, :deposit_to_account_code),
      fees: parse_optional_decimal(payload, :fees),
      balance_transaction_id: get_field(payload, :balance_transaction_id),
      fee_amount: parse_optional_decimal(payload, :fee_amount),
      net_amount: parse_optional_decimal(payload, :net_amount),
      tax_amount: parse_optional_decimal(payload, :tax_amount),
      fee_details: get_field(payload, :fee_details, []),
      settlement_payout_id: get_field(payload, :settlement_payout_id),
      source_currency: get_field(payload, :source_currency),
      settlement_currency: get_field(payload, :settlement_currency),
      exchange_rate: parse_optional_decimal(payload, :exchange_rate),
      occurred_at: get_field(payload, :occurred_at),
      settled_at: get_field(payload, :settled_at),
      dimensions: get_field(payload, :dimensions, %{}),
      source_metadata: get_field(payload, :source_metadata, %{}),
      metadata: get_field(payload, :metadata, %{})
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end

  defp build_allocations(payload) do
    payload
    |> get_field(:allocations, [])
    |> allocations_from_payload(payload)
  end

  defp allocations_from_payload(allocations, _payload)
       when is_list(allocations) and allocations != [] do
    Enum.map(allocations, fn allocation ->
      %Allocation{
        allocation_id: get_field(allocation, :allocation_id),
        invoice_id: get_field(allocation, :invoice_id),
        amount: CanonicalDoc.parse_decimal(get_field(allocation, :amount)),
        allocated_at: get_field(allocation, :allocated_at),
        document_amount: parse_optional_decimal(allocation, :document_amount),
        document_currency: get_field(allocation, :document_currency),
        settlement_amount: parse_optional_decimal(allocation, :settlement_amount),
        settlement_currency: get_field(allocation, :settlement_currency),
        original_document_amount: parse_optional_decimal(allocation, :original_document_amount),
        original_functional_carrying_amount:
          parse_optional_decimal(allocation, :original_functional_carrying_amount),
        previously_applied_document_amount:
          parse_optional_decimal(allocation, :previously_applied_document_amount),
        previously_relieved_functional_amount:
          parse_optional_decimal(allocation, :previously_relieved_functional_amount),
        historical_rate: parse_optional_decimal(allocation, :historical_rate),
        historical_rate_date: get_field(allocation, :historical_rate_date),
        historical_rate_source: get_field(allocation, :historical_rate_source),
        historical_rate_metadata: get_field(allocation, :historical_rate_metadata, %{}),
        operational_adjustments: get_field(allocation, :operational_adjustments, []),
        final_allocation: get_field(allocation, :final_allocation, false)
      }
    end)
  end

  defp allocations_from_payload(_allocations, payload) do
    case get_field(payload, :invoice_id) do
      invoice_id when is_binary(invoice_id) and invoice_id != "" ->
        [
          %Allocation{
            invoice_id: invoice_id,
            amount: CanonicalDoc.parse_decimal(get_field(payload, :amount)),
            allocated_at: nil
          }
        ]

      _ ->
        []
    end
  end

  defp invoice_id(payload, allocations) do
    header_invoice_id = get_field(payload, :invoice_id)

    allocation_invoice_ids =
      allocations
      |> Enum.map(& &1.invoice_id)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    case {header_invoice_id, allocation_invoice_ids} do
      {nil, [allocation_invoice_id]} -> allocation_invoice_id
      {nil, _none_or_multiple} -> nil
      {header_invoice_id, _allocation_invoice_ids} -> header_invoice_id
    end
  end

  defp parse_optional_decimal(payload, key) do
    case get_field(payload, key) do
      nil -> nil
      value -> CanonicalDoc.parse_decimal(value)
    end
  end

  defp get_field(map, key, default \\ nil) do
    Map.get(map, key) || Map.get(map, to_string(key)) || default
  end
end
