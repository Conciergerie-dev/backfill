# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Deduction do
  @moduledoc """
  Fork: how much of a purchase's VAT the company deducts. `full`, `none`, or `partial` with a
  coefficient applied to bills of a shared activity; never a default.
  """

  alias Backfill.Money.Currency

  @type setting :: :full | :none | {:partial, Decimal.t()} | :unset

  @spec setting(map() | nil) :: setting()
  def setting(settings) when is_map(settings) do
    case {value(settings, "deduction"), coefficient(value(settings, "coefficient"))} do
      {"full", _} -> :full
      {"none", _} -> :none
      {"partial", {:ok, coefficient}} -> {:partial, coefficient}
      _other -> :unset
    end
  end

  def setting(_settings), do: :unset

  @spec rate(setting(), String.t() | nil) :: {:ok, Decimal.t()} | {:error, :vat_deduction_unset}
  def rate(:full, _allocation), do: {:ok, Decimal.new(1)}
  def rate(:none, _allocation), do: {:ok, Decimal.new(0)}
  def rate({:partial, _}, "taxed"), do: {:ok, Decimal.new(1)}
  def rate({:partial, _}, "exempt"), do: {:ok, Decimal.new(0)}

  def rate({:partial, coefficient}, _shared),
    do: {:ok, Decimal.div(coefficient, Decimal.new(100))}

  def rate(:unset, _allocation), do: {:error, :vat_deduction_unset}

  @spec split(Decimal.t(), Decimal.t(), String.t()) :: {Decimal.t(), Decimal.t()}
  def split(tax, rate, currency) do
    deductible = Currency.round!(Decimal.mult(tax, rate), currency)
    {deductible, Decimal.sub(tax, deductible)}
  end

  @spec from_form(map()) :: {:ok, map()} | {:error, :invalid_coefficient | :invalid_deduction}
  def from_form(%{"deduction" => deduction}) when deduction in ["full", "none"],
    do: {:ok, %{"deduction" => deduction}}

  def from_form(%{"deduction" => "partial"} = params) do
    case coefficient(params["coefficient"]) do
      {:ok, _coefficient} ->
        {:ok, %{"deduction" => "partial", "coefficient" => String.trim(params["coefficient"])}}

      :error ->
        {:error, :invalid_coefficient}
    end
  end

  def from_form(_params), do: {:error, :invalid_deduction}

  defp value(settings, "deduction"), do: settings["deduction"] || settings[:deduction]
  defp value(settings, "coefficient"), do: settings["coefficient"] || settings[:coefficient]

  defp coefficient(value) when is_binary(value) do
    with {decimal, ""} <- Decimal.parse(String.trim(value)),
         true <- Decimal.compare(decimal, 0) != :lt and Decimal.compare(decimal, 100) != :gt do
      {:ok, decimal}
    else
      _invalid -> :error
    end
  end

  defp coefficient(_value), do: :error
end
