# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.BillPayment do
  @moduledoc """
  Canonical representation for bill payments (AP Payments).
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.BillPaymentAllocation, as: Allocation
  alias Backfill.Canonical.PaymentMethodType

  defstruct [
    # Identity fields
    :source_id,
    :connection_id,
    :source_system,
    :subsidiary_id,
    :vendor_id,
    :bill_id,
    :payment_number,
    :amount,
    :currency,
    :payment_date,
    :payment_method,
    :payment_account_id,
    :payment_method_type,
    :payment_method_details,
    :memo,
    :status,
    :approval_status,
    :is_1099_eligible,
    :form_1099_type,
    allocations: [],
    metadata: %{}
  ]

  def from_payload(payload) do
    allocations = build_allocations(payload)
    status = payload.status || "completed"

    approval_status =
      Map.get(payload, :approval_status) ||
        case status do
          "void" -> "void"
          :void -> "void"
          _ -> "approved"
        end

    %__MODULE__{
      source_id: payload.source_id || payload.payment_id,
      connection_id: Map.get(payload, :connection_id),
      source_system: payload.source_system || "api",
      subsidiary_id: Map.get(payload, :subsidiary_id),
      vendor_id: payload.vendor_id,
      bill_id: payload.bill_id || first_allocated_bill_id(allocations),
      payment_number: Map.get(payload, :payment_number),
      amount: CanonicalDoc.parse_decimal(payload.amount),
      currency: payload.currency,
      payment_date: payload.payment_date,
      payment_method: payload.payment_method,
      payment_account_id: Map.get(payload, :payment_account_id),
      payment_method_type: PaymentMethodType.from_payload(payload),
      payment_method_details: Map.get(payload, :payment_method_details, %{}) || %{},
      memo: Map.get(payload, :memo),
      status: status,
      approval_status: approval_status,
      is_1099_eligible: Map.get(payload, :is_1099_eligible, false),
      form_1099_type: Map.get(payload, :form_1099_type),
      allocations: allocations,
      metadata: payload.metadata || %{}
    }
  end

  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end

  defp build_allocations(payload) do
    case Map.get(payload, :allocations) do
      allocations when is_list(allocations) and allocations != [] ->
        Enum.map(allocations, &build_allocation/1)

      _ ->
        build_single_allocation(payload)
    end
  end

  defp build_single_allocation(payload) do
    case {Map.get(payload, :bill_id), Map.get(payload, :amount)} do
      {bill_id, amount} when is_binary(bill_id) and amount not in [nil, ""] ->
        [
          %Allocation{
            bill_id: bill_id,
            amount: CanonicalDoc.parse_decimal(amount),
            allocated_on: Map.get(payload, :payment_date)
          }
        ]

      _ ->
        []
    end
  end

  defp build_allocation(%{} = allocation) do
    %Allocation{
      allocation_id: map_value(allocation, "allocation_id"),
      bill_id: map_value(allocation, "bill_id"),
      amount: map_value(allocation, "amount") |> CanonicalDoc.parse_decimal(),
      allocated_on:
        map_value(allocation, "allocated_on") || map_value(allocation, "allocated_at"),
      document_amount: parse_optional_decimal(allocation, "document_amount"),
      document_currency: map_value(allocation, "document_currency"),
      settlement_amount: parse_optional_decimal(allocation, "settlement_amount"),
      settlement_currency: map_value(allocation, "settlement_currency"),
      original_document_amount: parse_optional_decimal(allocation, "original_document_amount"),
      original_functional_carrying_amount:
        parse_optional_decimal(allocation, "original_functional_carrying_amount"),
      previously_applied_document_amount:
        parse_optional_decimal(allocation, "previously_applied_document_amount"),
      previously_relieved_functional_amount:
        parse_optional_decimal(allocation, "previously_relieved_functional_amount"),
      historical_rate: parse_optional_decimal(allocation, "historical_rate"),
      historical_rate_date: map_value(allocation, "historical_rate_date"),
      historical_rate_source: map_value(allocation, "historical_rate_source"),
      historical_rate_metadata: map_value(allocation, "historical_rate_metadata") || %{},
      operational_adjustments: map_value(allocation, "operational_adjustments") || [],
      final_allocation: map_value(allocation, "final_allocation") || false
    }
  end

  defp build_allocation(_), do: %Allocation{}

  defp first_allocated_bill_id([%Allocation{bill_id: bill_id}]), do: bill_id
  defp first_allocated_bill_id(_), do: nil

  defp map_value(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, String.to_existing_atom(key))
  rescue
    ArgumentError -> Map.get(map, key)
  end

  defp parse_optional_decimal(map, key) do
    case map_value(map, key) do
      nil -> nil
      value -> CanonicalDoc.parse_decimal(value)
    end
  end
end
