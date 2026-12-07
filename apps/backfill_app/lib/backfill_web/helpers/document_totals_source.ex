# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.DocumentTotalsSource do
  @moduledoc """
  Shared source for `TransactionTotalsPanel` data across document types.

  Document LiveViews feed the panel two inputs:

    * `calculation` — the normalized `metadata.calculation` block written by the
      calculator pipeline (totals + accepted_components + conflicts + warnings).
      `nil` when the canonical payload has no calculation block yet.
    * `rollup_totals` — a totals map built from the resource's first-class
      rollup columns (`:subtotal`, `:tax_amount`, `:discount_amount`,
      `:total_amount`), rendered by the panel when no calculation metadata is
      present.

  This module is record-agnostic: every workflow-backed document resource
  exposes the same first-class rollup fields, so the same functions serve
  every document type.
  """

  @doc """
  Extracts and normalizes the calculation block from a canonical payload.

  Returns the shape `TransactionTotalsPanel` expects (string keys, with all
  four sections defaulted), or `nil` when the payload lacks a calculation.
  """
  @spec persisted_calculation(map() | nil) :: map() | nil
  def persisted_calculation(payload) when is_map(payload) do
    case get_in(payload, ["metadata", "calculation"]) do
      %{} = calculation ->
        %{
          "totals" => calculation["totals"] || %{},
          "accepted_components" => calculation["accepted_components"] || [],
          "conflicts" => calculation["conflicts"] || [],
          "warnings" => calculation["warnings"] || []
        }

      _ ->
        nil
    end
  end

  def persisted_calculation(_payload), do: nil

  @doc """
  Builds a totals map from a resource's first-class rollup columns for the
  panel to render when no calculation metadata is present.

  Reads `:currency`, `:subtotal`, `:discount_amount`, `:tax_amount`, and
  `:total_amount` when present. For amount-only records (payment,
  bill_payment, bank_transfer, deposit, payout, etc.) that expose only
  `:amount`, subtotal and total both fall back to that single amount so the
  panel renders a clean `Subtotal + Total` pair instead of zeros.
  """
  @spec rollup_totals(map()) :: map()
  def rollup_totals(record) when is_map(record) do
    total = Map.get(record, :total_amount) || Map.get(record, :amount)
    subtotal = Map.get(record, :subtotal) || total

    %{
      "currency" => Map.get(record, :currency),
      "subtotal" => decimal_to_string(subtotal),
      "discount" => decimal_to_string(Map.get(record, :discount_amount)),
      "tax" => decimal_to_string(Map.get(record, :tax_amount)),
      "total" => decimal_to_string(total)
    }
  end

  defp decimal_to_string(nil), do: "0"
  defp decimal_to_string(%Decimal{} = decimal), do: Decimal.to_string(decimal, :normal)
  defp decimal_to_string(value) when is_binary(value), do: value
  defp decimal_to_string(value) when is_integer(value), do: Integer.to_string(value)

  defp decimal_to_string(value) when is_float(value),
    do: value |> Decimal.from_float() |> Decimal.to_string(:normal)

  defp decimal_to_string(_), do: "0"
end
