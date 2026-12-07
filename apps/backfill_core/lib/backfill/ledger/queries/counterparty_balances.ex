# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Queries.CounterpartyBalances do
  @moduledoc "Combines document and credit aggregates without adding different currencies."

  @doc """
  Returns balances by transaction currency. Legacy scalar fields are available
  only for an empty or single-currency balance; mixed-currency scalars are nil.
  """
  def summarize(documents, credits, total_key) do
    zero = Decimal.new(0)
    fields = [total_key, :total_paid, :balance_due, :unapplied_credits, :net_balance]
    empty = Map.new(fields, &{&1, zero})
    documents = Map.new(documents, &{&1.currency, &1})
    credits = Map.new(credits, &{&1.currency, &1.unapplied_credits})

    totals =
      (Map.keys(documents) ++ Map.keys(credits))
      |> Enum.uniq()
      |> Map.new(fn currency ->
        document = Map.get(documents, currency, empty)
        balance_due = document.balance_due || zero
        credit = Map.get(credits, currency, zero)

        {currency,
         %{
           total_key => Map.get(document, total_key) || zero,
           :total_paid => document.total_paid || zero,
           :balance_due => balance_due,
           :unapplied_credits => credit,
           :net_balance => Decimal.sub(balance_due, credit)
         }}
      end)

    {currency, legacy} =
      case Map.to_list(totals) do
        [] -> {nil, empty}
        [{currency, amounts}] -> {currency, amounts}
        _mixed -> {nil, Map.new(fields, &{&1, nil})}
      end

    Map.merge(legacy, %{currency: currency, totals_by_currency: totals})
  end
end
