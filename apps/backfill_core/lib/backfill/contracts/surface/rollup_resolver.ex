# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.RollupResolver do
  @moduledoc """
  Shared resolver for workflow-backed document rollups across projection adapters.

  Precedence:
    1. Persisted first-class rollups on the Ash resource.
    2. `metadata.calculation.totals` block from the canonical payload.
    3. Line-derived rollups (when lines are loaded).
    4. Fallback to `total_amount` as subtotal with zero tax/discount.

  Returned map always has keys `:subtotal`, `:tax_amount`, `:discount_amount`
  as `Decimal`s (or `nil` when nothing can be derived).
  """

  alias Decimal, as: D

  @type rollups :: %{subtotal: D.t() | nil, tax_amount: D.t() | nil, discount_amount: D.t() | nil}

  @spec resolve(map(), list(), map()) :: rollups()
  def resolve(document, lines \\ [], payload \\ %{}) do
    document = document || %{}
    payload = payload || %{}

    with nil <- persisted_rollups(document),
         nil <- calculation_rollups(payload),
         nil <- line_rollups(lines) do
      fallback_rollups(document)
    end
  end

  defp persisted_rollups(document) do
    subtotal = Map.get(document, :subtotal)
    tax = Map.get(document, :tax_amount)
    discount = Map.get(document, :discount_amount)

    if not is_nil(subtotal) and not is_nil(tax) and not is_nil(discount) do
      %{subtotal: subtotal, tax_amount: tax, discount_amount: discount}
    end
  end

  defp calculation_rollups(payload) do
    case get_in(payload, ["metadata", "calculation", "totals"]) do
      %{} = totals ->
        %{
          subtotal: decimal_value(totals["subtotal"] || totals[:subtotal]),
          tax_amount: decimal_value(totals["tax"] || totals[:tax]),
          discount_amount: decimal_value(calculation_discount(totals))
        }

      _ ->
        nil
    end
  end

  defp calculation_discount(totals) do
    totals["discount"] || totals[:discount] || totals["discounts"] || totals[:discounts]
  end

  defp line_rollups(lines) do
    case List.wrap(lines) do
      [] -> nil
      list -> derive_from_lines(list)
    end
  end

  defp fallback_rollups(document) do
    total_amount = Map.get(document, :total_amount) || Map.get(document, :amount)

    %{
      subtotal: decimal_value(total_amount),
      tax_amount: D.new("0"),
      discount_amount: D.new("0")
    }
  end

  defp derive_from_lines(lines) do
    {subtotal, tax_amount, discount_amount} =
      Enum.reduce(List.wrap(lines), {D.new("0"), D.new("0"), D.new("0")}, fn line, {s, t, d} ->
        amount = decimal_value(Map.get(line, :amount) || Map.get(line, "amount"))

        case Map.get(line, :line_type) || Map.get(line, "line_type") do
          :tax -> {s, D.add(t, amount), d}
          "tax" -> {s, D.add(t, amount), d}
          :discount -> {s, t, D.add(d, amount)}
          "discount" -> {s, t, D.add(d, amount)}
          _ -> {D.add(s, amount), t, d}
        end
      end)

    %{subtotal: subtotal, tax_amount: tax_amount, discount_amount: discount_amount}
  end

  defp decimal_value(nil), do: D.new("0")
  defp decimal_value(%D{} = value), do: value
  defp decimal_value(value) when is_binary(value), do: D.new(value)
  defp decimal_value(value) when is_integer(value), do: D.new(value)

  defp decimal_value(value) when is_float(value) do
    value
    |> :erlang.float_to_binary([:compact, decimals: 6])
    |> D.new()
  end

  defp decimal_value(_), do: D.new("0")
end
