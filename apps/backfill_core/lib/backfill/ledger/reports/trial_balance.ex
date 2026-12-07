# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.TrialBalance do
  @moduledoc """
  Trial Balance report generator.

  Generates a trial balance as of a given date, with optional dimension filtering
  for class, location, or custom dimension queries.

  ## Options

    * `:assert_balanced?` - Raise if debits != credits (default: true)
    * `:dimensions` - Map or keyword list of dimension filters (e.g., `%{"class" => "retail"}`)

  ## Example

      TrialBalance.generate(tenant_id, ~D[2025-01-31], dimensions: %{"location" => "us-west"})
  """

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.CurrencyResolution
  alias Backfill.Ledger.Reports.DimensionFilter
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @gl_statuses [:posted, :pending_reversal, :reversed]

  @doc """
  Generate a trial balance as of the given date.

  ## Options

    * `:assert_balanced?` - Raise if debits != credits (default: true)
    * `:dimensions` - Map or keyword list of dimension filters

  Returns a map with:
    * `:tenant_id` - The tenant ID
    * `:as_of_date` - The as-of date
    * `:rows` - List of account rows with balances
    * `:totals` - Total debits and credits
    * `:balanced?` - Whether debits equal credits
    * `:dimensions` - Applied dimension filters (if any)
  """
  def generate(tenant_id, %Date{} = as_of_date, opts \\ []) when is_binary(tenant_id) do
    assert_balanced? = Keyword.get(opts, :assert_balanced?, true)
    dimensions = Keyword.get(opts, :dimensions)

    TenantContext.with(tenant_id, fn ->
      CurrencyResolution.ensure_resolved!(tenant_id, nil, as_of_date)
      rows = fetch_rows(tenant_id, as_of_date, dimensions)

      totals =
        Enum.reduce(rows, %{debits: Decimal.new(0), credits: Decimal.new(0)}, fn row, acc ->
          %{
            debits: Decimal.add(acc.debits, row.debit_total),
            credits: Decimal.add(acc.credits, row.credit_total)
          }
        end)

      balanced? = Decimal.equal?(totals.debits, totals.credits)

      report = %{
        tenant_id: tenant_id,
        as_of_date: as_of_date,
        rows: rows,
        totals: totals,
        balanced?: balanced?,
        dimensions: normalize_dimensions(dimensions)
      }

      if assert_balanced? and not balanced? do
        raise ArgumentError,
              "trial balance is unbalanced (debits=#{totals.debits} credits=#{totals.credits})"
      end

      report
    end)
  end

  defp fetch_rows(tenant_id, as_of_date, dimensions) do
    query =
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        left_join: a in Account,
        on: a.id == l.account_id,
        where: l.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date <= ^as_of_date,
        group_by: [l.account_id, a.code, a.name, a.type],
        order_by: [asc: a.code, asc: a.name],
        select: %{
          account_id: l.account_id,
          account_code: a.code,
          account_name: a.name,
          account_type: a.type,
          debit_total: fragment("COALESCE(SUM(?), 0)", l.functional_debit_amount),
          credit_total: fragment("COALESCE(SUM(?), 0)", l.functional_credit_amount)
        }
      )

    query
    |> DimensionFilter.apply_dimension_filter(dimensions)
    |> Repo.all()
    |> Enum.map(fn row ->
      debit_total = ensure_decimal(row.debit_total)
      credit_total = ensure_decimal(row.credit_total)

      Map.merge(row, %{
        debit_total: debit_total,
        credit_total: credit_total,
        net_debit: max_decimal(Decimal.sub(debit_total, credit_total), Decimal.new(0)),
        net_credit: max_decimal(Decimal.sub(credit_total, debit_total), Decimal.new(0))
      })
    end)
  end

  defp normalize_dimensions(nil), do: nil
  defp normalize_dimensions(dims) when dims == %{}, do: nil
  defp normalize_dimensions(dims) when dims == [], do: nil

  defp normalize_dimensions(dims) when is_list(dims) do
    Map.new(dims, fn {k, v} -> {to_string(k), v} end)
  end

  defp normalize_dimensions(dims) when is_map(dims), do: dims

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)

  defp max_decimal(%Decimal{} = a, %Decimal{} = b) do
    case Decimal.compare(a, b) do
      :lt -> b
      _ -> a
    end
  end
end
