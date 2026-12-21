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

  @doc """
  True when a purchase carries VAT that `VatPurchaseLines` will split: either a non-zero
  `line_type == "tax"` line, or a positive header `tax_amount` outside HT charge lines
  (matching `lines + tax == total`).
  """
  @spec carries_vat?([map()] | nil, term(), term()) :: boolean()
  def carries_vat?(lines, tax_amount \\ nil, total_amount \\ nil) do
    has_tax_line?(lines) or header_outside_lines?(lines, tax_amount, total_amount)
  end

  @doc """
  True when `VendorBillPack` needs the default `"expense"` account slot because the bill has no
  charge lines or at least one charge line lacks an explicit `account_id`.
  """
  @spec needs_default_expense_slot?([map()] | nil) :: boolean()
  def needs_default_expense_slot?(lines) do
    charges = Enum.reject(List.wrap(lines), &tax_line?/1)

    charges == [] or
      Enum.any?(charges, fn line ->
        account_id = line["account_id"] || line[:account_id]
        not (is_binary(account_id) and account_id != "")
      end)
  end

  defp has_tax_line?(lines) do
    lines
    |> List.wrap()
    |> Enum.any?(fn line ->
      tax_line?(line) and non_zero_decimal?(line["amount"] || line[:amount])
    end)
  end

  defp header_outside_lines?(lines, tax_amount, total_amount) do
    charges = Enum.reject(List.wrap(lines), &tax_line?/1)

    positive_decimal?(tax_amount) and
      not is_nil(total_amount) and
      charges != [] and
      header_matches_total?(charges, tax_amount, total_amount)
  end

  defp header_matches_total?(charges, tax_amount, total_amount) do
    with {:ok, header_tax} <- Decimal.cast(tax_amount),
         {:ok, total} <- Decimal.cast(total_amount) do
      charges
      |> Enum.reduce(header_tax, &add_line_amount/2)
      |> Decimal.equal?(total)
    else
      _other -> false
    end
  end

  defp add_line_amount(line, acc) do
    case Decimal.cast(line["amount"] || line[:amount]) do
      {:ok, dec} -> Decimal.add(acc, dec)
      :error -> acc
    end
  end

  defp tax_line?(line), do: to_string(line["line_type"] || line[:line_type]) == "tax"

  defp non_zero_decimal?(nil), do: false

  defp non_zero_decimal?(value) do
    case Decimal.cast(value) do
      {:ok, dec} -> not Decimal.equal?(dec, 0)
      :error -> false
    end
  end

  defp positive_decimal?(nil), do: false

  defp positive_decimal?(value) do
    case Decimal.cast(value) do
      {:ok, dec} -> Decimal.compare(dec, 0) == :gt
      :error -> false
    end
  end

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
