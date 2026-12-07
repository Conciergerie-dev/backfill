# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Banking.CurrencyReconciliation do
  @moduledoc """
  Produces immutable native and functional reconciliation snapshots.

  Statement and book amounts are compared in the bank-account currency. Functional
  values, fees, tolerances, and any FX residual are calculated independently so a
  native match can never be mistaken for a functional-currency match.
  """

  alias Backfill.Finance.FxRates
  alias Backfill.Money.Currency

  @spec snapshot(
          String.t(),
          String.t(),
          String.t(),
          Date.t(),
          Decimal.t(),
          Decimal.t(),
          keyword()
        ) :: {:ok, map()} | {:error, :rate_unavailable | :stale_rate}
  def snapshot(
        tenant_id,
        statement_currency,
        functional_currency,
        rate_date,
        statement_balance,
        book_balance,
        opts \\ []
      ) do
    statement_currency = Currency.normalize_code!(statement_currency)
    functional_currency = Currency.normalize_code!(functional_currency)
    fee_amount = Keyword.get(opts, :fee_amount, Decimal.new(0))
    statement_tolerance = Keyword.get(opts, :statement_tolerance, Decimal.new(0))
    functional_tolerance = Keyword.get(opts, :functional_tolerance, Decimal.new(0))

    with {:ok, quote} <-
           FxRates.rate_on(
             tenant_id,
             statement_currency,
             functional_currency,
             rate_date,
             rate_type: Keyword.get(opts, :rate_type, :spot)
           ) do
      functional_statement =
        Keyword.get_lazy(opts, :functional_statement_balance, fn ->
          convert(statement_balance, quote.rate, functional_currency)
        end)

      functional_book =
        Keyword.get_lazy(opts, :functional_book_balance, fn ->
          convert(book_balance, quote.rate, functional_currency)
        end)

      functional_fee =
        Keyword.get_lazy(opts, :functional_fee_amount, fn ->
          convert(fee_amount, quote.rate, functional_currency)
        end)

      statement_difference =
        statement_balance
        |> Decimal.sub(book_balance)
        |> Decimal.sub(fee_amount)
        |> Currency.round!(statement_currency)

      functional_difference =
        functional_statement
        |> Decimal.sub(functional_book)
        |> Decimal.sub(functional_fee)
        |> Currency.round!(functional_currency)

      expected_functional_difference =
        convert(statement_difference, quote.rate, functional_currency)

      fx_residual =
        functional_difference
        |> Decimal.sub(expected_functional_difference)
        |> Currency.round!(functional_currency)

      {:ok,
       %{
         statement_currency: statement_currency,
         functional_currency: functional_currency,
         fx_rate: quote.rate,
         statement_ending_balance: statement_balance,
         ending_book_balance: book_balance,
         functional_statement_ending_balance: functional_statement,
         functional_ending_book_balance: functional_book,
         difference: statement_difference,
         functional_difference: functional_difference,
         fee_amount: fee_amount,
         functional_fee_amount: functional_fee,
         fx_residual: fx_residual,
         statement_tolerance: statement_tolerance,
         functional_tolerance: functional_tolerance,
         native_balanced?: within?(statement_difference, statement_tolerance),
         functional_balanced?: within?(functional_difference, functional_tolerance),
         fx_balanced?: within?(fx_residual, functional_tolerance),
         rate_source: quote.source,
         rate_effective_date: quote.effective_date,
         rate_record_ids: quote.rate_record_ids
       }}
    end
  end

  @spec balanced?(map()) :: boolean()
  def balanced?(reconciliation) do
    within?(reconciliation.difference || Decimal.new(0), reconciliation.statement_tolerance) and
      within?(
        reconciliation.functional_difference || Decimal.new(0),
        reconciliation.functional_tolerance
      ) and
      within?(reconciliation.fx_residual || Decimal.new(0), reconciliation.functional_tolerance)
  end

  defp convert(amount, rate, currency) do
    amount
    |> Decimal.mult(rate)
    |> Currency.round!(currency)
  end

  defp within?(amount, tolerance),
    do:
      Decimal.compare(Decimal.abs(amount), Decimal.abs(tolerance || Decimal.new(0))) in [
        :lt,
        :eq
      ]
end
