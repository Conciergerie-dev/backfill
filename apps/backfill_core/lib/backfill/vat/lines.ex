# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Lines do
  @moduledoc """
  Bill lines of a purchase document from its VAT amounts: one charge line and one `tax` line per
  rate when the amounts add up, else one line at the total marked `vat_to_check`.
  """

  alias Backfill.Money.Currency
  alias Backfill.Vat.Amounts

  @tolerance Decimal.new("0.05")
  @no_vat_status %{
    "reverse_charge" => "reverse_charge",
    "not_applicable_293b" => "not_applicable",
    "exempt" => "exempt"
  }

  @type result :: %{
          lines: [map()],
          subtotal: String.t() | nil,
          tax_amount: String.t() | nil,
          metadata: %{String.t() => term()}
        }

  @spec build(Amounts.t(), String.t(), String.t()) :: result()
  def build(amounts, currency, description) do
    cond do
      Map.has_key?(@no_vat_status, amounts.mention) and amounts.total ->
        line =
          charge(amounts.total, description, %{"tax_status" => @no_vat_status[amounts.mention]})

        finish([line], amounts, currency, false, :no_tax)

      breakdown_coherent?(amounts) ->
        charges =
          Enum.map(amounts.breakdown, fn r ->
            charge(r.taxable_amount, "#{description} (TVA #{fmt_rate(r.rate)} %)", %{})
          end)

        taxes = Enum.map(amounts.breakdown, &tax_line/1)
        finish(charges ++ taxes, amounts, currency, false, :balanced)

      totals_coherent?(amounts) ->
        lines = [
          charge(amounts.subtotal, description, %{}),
          %{
            "line_type" => "tax",
            "amount" => amounts.tax_amount,
            "description" => "TVA",
            "tax_amount" => amounts.tax_amount,
            "tax_status" => "taxable"
          }
        ]

        finish(lines, amounts, currency, false, :balanced)

      amounts.total ->
        finish([charge(amounts.total, description, %{})], amounts, currency, true, :no_tax)

      true ->
        finish([], amounts, currency, true, :no_tax)
    end
  end

  @doc "The lines of an amount known only with its VAT included, at a single rate."
  @spec from_gross(Decimal.t(), Decimal.t(), String.t(), String.t()) :: [map()]
  def from_gross(gross, rate, currency, description) do
    total = Currency.round!(dabs(gross), currency)
    divisor = Decimal.add(100, rate)
    tax = total |> Decimal.mult(rate) |> Decimal.div(divisor) |> Currency.round!(currency)

    breakdown = [%{rate: rate, taxable_amount: Decimal.sub(total, tax), tax_amount: tax}]

    build(
      %{total: total, subtotal: nil, tax_amount: nil, breakdown: breakdown, mention: "none"},
      currency,
      description
    ).lines
  end

  @spec coherent?(Amounts.t(), String.t()) :: boolean()
  def coherent?(amounts, _currency), do: breakdown_coherent?(amounts) or totals_coherent?(amounts)

  defp breakdown_coherent?(%{breakdown: []}), do: false
  defp breakdown_coherent?(%{total: nil}), do: false

  defp breakdown_coherent?(amounts) do
    ht = sum(Enum.map(amounts.breakdown, & &1.taxable_amount))
    tva = sum(Enum.map(amounts.breakdown, & &1.tax_amount))

    close?(Decimal.add(dabs(ht), dabs(tva)), dabs(amounts.total)) and
      (is_nil(amounts.subtotal) or
         (not is_nil(amounts.tax_amount) and close?(dabs(ht), dabs(amounts.subtotal)))) and
      (is_nil(amounts.tax_amount) or close?(dabs(tva), dabs(amounts.tax_amount)))
  end

  defp totals_coherent?(%{total: total, subtotal: subtotal, tax_amount: tax})
       when not is_nil(total) and not is_nil(subtotal) and not is_nil(tax),
       do: close?(dabs(Decimal.add(subtotal, tax)), dabs(total))

  defp totals_coherent?(_amounts), do: false

  defp charge(amount, description, extra),
    do: Map.merge(%{"amount" => amount, "description" => description}, extra)

  defp tax_line(r) do
    %{
      "line_type" => "tax",
      "amount" => r.tax_amount,
      "description" => "TVA #{fmt_rate(r.rate)} %",
      "tax_rate" => r.rate,
      "taxable_amount" => r.taxable_amount,
      "tax_amount" => r.tax_amount,
      "tax_status" => "taxable"
    }
  end

  defp finish(lines, amounts, currency, to_check, kind) do
    negative? = amounts.total && Decimal.negative?(amounts.total)

    lines =
      lines
      |> Enum.map(&sign_line(&1, negative?, currency))
      |> balance(amounts.total, currency, kind)

    charges = Enum.reject(lines, &(&1["line_type"] == "tax"))
    taxes = Enum.filter(lines, &(&1["line_type"] == "tax"))

    %{
      lines: Enum.map(lines, &stringify(&1, currency)),
      subtotal: if(charges == [], do: nil, else: money(sum_amounts(charges), currency)),
      tax_amount:
        if(kind == :balanced and taxes != [], do: money(sum_amounts(taxes), currency), else: nil),
      metadata: %{"vat_mention" => amounts.mention, "vat_to_check" => to_check}
    }
  end

  defp sign_line(line, negative?, currency) do
    signed = fn value ->
      value = Currency.round!(dabs(value), currency)
      if negative?, do: Decimal.negate(value), else: value
    end

    line
    |> Map.update!("amount", signed)
    |> update_present("taxable_amount", signed)
    |> update_present("tax_amount", signed)
  end

  defp update_present(map, key, fun),
    do: if(Map.has_key?(map, key), do: Map.update!(map, key, fun), else: map)

  # The supplier's rounding gap (≤ 0.05) goes to the last charge line, so lines sum to the total.
  defp balance(lines, total, currency, :balanced) when not is_nil(total) do
    gap = Decimal.sub(Currency.round!(total, currency), sum_amounts(lines))

    index =
      lines
      |> Enum.with_index()
      |> Enum.reject(fn {l, _} -> l["line_type"] == "tax" end)
      |> List.last()
      |> elem(1)

    List.update_at(lines, index, &Map.update!(&1, "amount", fn a -> Decimal.add(a, gap) end))
  end

  defp balance(lines, _total, _currency, _kind), do: lines

  defp stringify(line, currency) do
    line
    |> Map.update!("amount", &money(&1, currency))
    |> update_present("taxable_amount", &money(&1, currency))
    |> update_present("tax_amount", &money(&1, currency))
  end

  defp money(value, currency),
    do: value |> Currency.round!(currency) |> Decimal.to_string(:normal)

  defp sum_amounts(lines), do: sum(Enum.map(lines, & &1["amount"]))
  defp sum(values), do: Enum.reduce(values, Decimal.new(0), &Decimal.add/2)
  defp dabs(value), do: Decimal.abs(value)
  defp close?(a, b), do: Decimal.compare(Decimal.abs(Decimal.sub(a, b)), @tolerance) != :gt
  defp fmt_rate(rate), do: rate |> Decimal.normalize() |> Decimal.to_string(:normal)
end
