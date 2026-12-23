# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Amounts do
  @moduledoc "Normalized VAT amounts of a purchase document, read from an extraction or the review form."

  @mentions ~w(none reverse_charge not_applicable_293b exempt)

  @type rate :: %{rate: Decimal.t(), taxable_amount: Decimal.t(), tax_amount: Decimal.t()}
  @type t :: %{
          total: Decimal.t() | nil,
          subtotal: Decimal.t() | nil,
          tax_amount: Decimal.t() | nil,
          breakdown: [rate()],
          mention: String.t()
        }

  @spec from_extraction(map(), String.t()) :: t()
  def from_extraction(extracted, _proof) when is_map(extracted) do
    %{
      total: decimal(extracted["total_amount"]) || decimal(extracted["receipt_total"]),
      subtotal: decimal(extracted["subtotal"]),
      tax_amount: decimal(extracted["tax_amount"]),
      breakdown: breakdown(List.wrap(extracted["tax_breakdown"])),
      mention: mention(extracted["vat_mention"])
    }
    |> drop_contradicted_mention()
  end

  @spec from_form(map(), String.t()) :: t()
  def from_form(params, _proof) when is_map(params) do
    rates =
      case params["vat_rates"] do
        rates when is_map(rates) ->
          rates |> Enum.sort_by(fn {index, _} -> index_key(index) end) |> Enum.map(&elem(&1, 1))

        rates when is_list(rates) ->
          rates

        _none ->
          []
      end

    %{
      total: decimal(params["total_amount"]) || decimal(params["receipt_total"]),
      subtotal: decimal(params["subtotal"]),
      tax_amount: decimal(params["tax_amount"]),
      breakdown: breakdown(rates),
      mention: mention(params["vat_mention"])
    }
    |> drop_contradicted_mention()
  end

  defp index_key(index) do
    case Integer.parse(to_string(index)) do
      {int, ""} -> int
      _other -> 0
    end
  end

  defp breakdown(entries) do
    for entry when is_map(entry) <- entries,
        rate = decimal(entry["rate"]),
        taxable = decimal(entry["taxable_amount"]),
        tax = decimal(entry["tax_amount"]),
        rate && taxable && tax do
      %{rate: rate, taxable_amount: taxable, tax_amount: tax}
    end
  end

  defp mention(value) when value in @mentions, do: value
  defp mention(_value), do: "none"

  # The mention may concern a single line (insurance sold with a device): VAT charged wins.
  defp drop_contradicted_mention(amounts) do
    charged = [amounts.tax_amount | Enum.map(amounts.breakdown, & &1.tax_amount)]

    if Enum.any?(charged, &(&1 && not Decimal.equal?(&1, 0))),
      do: %{amounts | mention: "none"},
      else: amounts
  end

  @doc false
  def decimal(%Decimal{} = value), do: value
  def decimal(value) when is_integer(value), do: Decimal.new(value)
  def decimal(value) when is_float(value), do: Decimal.from_float(value)

  def decimal(value) when is_binary(value) do
    case value |> String.trim() |> String.replace(",", ".") |> Decimal.parse() do
      {decimal, ""} -> decimal
      _invalid -> nil
    end
  end

  def decimal(_value), do: nil
end
