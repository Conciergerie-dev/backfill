# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.VatPurchaseLines do
  @moduledoc """
  Fork: journal lines for the VAT of a purchase document. The deductible part goes to the
  `tax_recoverable` slot, the rest stays a cost on the document's expense account, following the
  company's VAT deduction setting and the bill's allocation.
  """

  import Backfill.Policies.PackHelpers

  alias Backfill.Connectors.Shared.LineNormalization
  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.Error.ConfigError
  alias Backfill.Vat.Deduction

  @spec build(map(), map(), map(), :debit | :credit, String.t() | nil) :: [map()]
  def build(canonical_version, config, account_map, side, expense_account_id) do
    case tax_amounts(canonical_version) do
      [] ->
        []

      taxes ->
        rate = deduction_rate(canonical_version, config)
        currency = Map.get(canonical_version, :currency) || "USD"

        Enum.flat_map(taxes, fn {amount, line} ->
          {deductible, rest} = Deduction.split(amount, rate, currency)

          parts = [
            {deductible, recoverable_account(account_map, deductible), "VAT recoverable"},
            {rest, expense_account_id, "Non-deductible VAT"}
          ]

          part_lines(parts, canonical_version, line, side)
        end)
    end
  end

  defp part_lines(parts, canonical_version, line, side) do
    for {part, account_id, memo} <- parts, not zero_decimal?(part) do
      journal_line(canonical_version, line, side, part, account_id, memo)
    end
  end

  defp tax_amounts(canonical_version) do
    line_taxes =
      canonical_version
      |> get_all_lines()
      |> LineNormalization.filter_by_type("tax")
      |> Enum.map(&{get_line_amount(&1), &1})
      |> Enum.reject(fn {amount, _line} -> zero_decimal?(amount) end)

    case {line_taxes, get_payload_tax(canonical_version)} do
      {[], nil} ->
        []

      {[], header_tax} ->
        if header_outside_lines?(canonical_version, header_tax),
          do: [{header_tax, %{}}],
          else: []

      {lines, _header} ->
        lines
    end
  end

  # A header tax only adds VAT when the lines are HT (lines + tax = total); over TTC lines,
  # or on a document without lines, it is already inside the total, as before the fork.
  defp header_outside_lines?(canonical_version, header_tax) do
    charges =
      canonical_version
      |> get_all_lines()
      |> Enum.reject(&(to_string(get_line_field(&1, :line_type)) == "tax"))

    total = get_total_amount(canonical_version)

    charges != [] and total != nil and
      charges
      |> Enum.map(&get_line_amount/1)
      |> Enum.reduce(header_tax, &Decimal.add/2)
      |> Decimal.equal?(total)
  end

  defp deduction_rate(canonical_version, config) do
    settings = get_in(config, [:tenant_settings, :vat_settings])
    allocation = get_in(canonical_version.payload || %{}, ["metadata", "vat_allocation"])

    case Deduction.rate(Deduction.setting(settings), allocation) do
      {:ok, rate} ->
        rate

      {:error, :vat_deduction_unset} ->
        raise ConfigError,
          message: "VAT deduction is not set for this company: choose it in Settings > Accounting"
    end
  end

  defp recoverable_account(account_map, amount) do
    if zero_decimal?(amount) do
      nil
    else
      get_in(account_map, ["tax_recoverable", :id]) ||
        raise ConfigError, message: "Missing required slot assignment: tax_recoverable"
    end
  end

  defp journal_line(canonical_version, line, side, amount, account_id, memo) do
    {debit, credit} = if side == :debit, do: {amount, nil}, else: {nil, amount}

    %{
      account_id: account_id,
      debit_amount: debit,
      credit_amount: credit,
      source_version_id: canonical_version.id,
      source_line_id: get_line_field(line, :line_ref) || get_line_field(line, :id),
      dimensions: DimensionExtractor.build_line_dimensions(canonical_version, line),
      metadata: tax_line_metadata(canonical_version, line),
      memo: memo
    }
  end
end
