# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.AccountBalances do
  @moduledoc """
  Shared account balance snapshots for ledger reports.

  Returns flat balance-sheet account rows as of a date. The helper preserves the
  same posted/pending-reversal/reversed lifecycle rules used by the formal
  reports, and applies the standard dimension filter to journal-entry lines.
  """

  import Ecto.Query, only: [from: 2, where: 3]

  alias Backfill.Ledger.CurrencyResolution
  alias Backfill.Ledger.Reports.DimensionFilter
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @balance_sheet_types ["asset", "liability", "equity"]
  @gl_statuses [:posted, :pending_reversal, :reversed]

  @doc """
  Returns balance-sheet account balances as of `as_of_date`.

  `account_type` may be `"asset"`, `"liability"`, `"equity"`, or `:all`.
  The `:all` option returns asset, liability, and equity accounts; revenue and
  expense accounts flow through net income instead of balance snapshots.
  """
  def as_of(tenant_id, %Date{} = as_of_date, account_type, dimensions \\ nil)
      when is_binary(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      CurrencyResolution.ensure_resolved!(tenant_id, nil, as_of_date)

      tenant_id
      |> base_query(as_of_date)
      |> filter_account_type(account_type)
      |> DimensionFilter.apply_dimension_filter(dimensions)
      |> Repo.all()
      |> Enum.map(&normalize_row/1)
    end)
  end

  defp base_query(tenant_id, as_of_date) do
    from(l in JournalEntryLine,
      join: e in JournalEntry,
      on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
      join: a in Account,
      on: a.id == l.account_id,
      where: l.tenant_id == ^tenant_id,
      where: e.status in ^@gl_statuses,
      where: e.entry_date <= ^as_of_date,
      group_by: [a.id, a.code, a.name, a.type, a.sub_type, a.slot, a.parent_account_id],
      order_by: [asc: a.code, asc: a.name],
      select: %{
        account_id: a.id,
        account_code: a.code,
        account_name: a.name,
        account_type: a.type,
        account_sub_type: a.sub_type,
        account_slot: a.slot,
        parent_account_id: a.parent_account_id,
        debit_total: fragment("COALESCE(SUM(?), 0)", l.functional_debit_amount),
        credit_total: fragment("COALESCE(SUM(?), 0)", l.functional_credit_amount)
      }
    )
  end

  defp filter_account_type(query, :all) do
    where(query, [l, e, a], a.type in ^@balance_sheet_types)
  end

  defp filter_account_type(query, account_type) when account_type in @balance_sheet_types do
    where(query, [l, e, a], a.type == ^account_type)
  end

  defp normalize_row(row) do
    debit_total = ensure_decimal(row.debit_total)
    credit_total = ensure_decimal(row.credit_total)

    balance =
      if row.account_type == "asset" do
        Decimal.sub(debit_total, credit_total)
      else
        Decimal.sub(credit_total, debit_total)
      end

    Map.merge(row, %{
      debit_total: debit_total,
      credit_total: credit_total,
      balance: balance
    })
  end

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)
end
