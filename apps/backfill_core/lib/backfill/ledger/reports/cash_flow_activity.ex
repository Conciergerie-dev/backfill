# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CashFlowActivity do
  @moduledoc "Journal-level evidence for excluding noncash investing and financing movements."

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.Reports.{CashFlowClassificationError, DimensionFilter}
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}

  @gl_statuses [:posted, :pending_reversal, :reversed]
  @zero Decimal.new(0)

  @doc """
  Returns noncash movements and the adjustments needed by the indirect method.

  Streams one journal at a time and retains totals by account, rather than all
  historical lines. Noncash reversals remove prior clearing ambiguity. Cash
  settlements do not erase it: without allocation evidence we cannot establish
  which operating/nonoperating obligation was settled. Journals are ordered by
  accounting date, then insertion time; later reversals cannot excuse an earlier
  ambiguous cash movement in the requested period.
  """
  def noncash_movements(tenant_id, start_date, end_date, dimensions, classify, income_addbacks) do
    Repo.with_tenant(tenant_id, fn ->
      query = entry_query(tenant_id, end_date, dimensions)
      historical = from([_l, e, _a] in query, where: e.entry_date < ^start_date)
      current = from([_l, e, _a] in query, where: e.entry_date >= ^start_date)

      clearing = historical_clearing(historical, classify)

      {_clearing, movements, adjustments} =
        current
        |> entries(classify)
        |> Enum.reduce({clearing, %{}, %{}}, &accumulate_entry(&1, &2, income_addbacks))

      {movements, Map.values(adjustments)}
    end)
  end

  defp historical_clearing(query, classify) do
    query
    |> entries(classify)
    |> Enum.reduce(%{}, fn rows, acc ->
      if cash_entry?(rows) or
           not Enum.any?(rows, &(&1.classification in [:investing, :financing])),
         do: acc,
         else: update_clearing(acc, rows)
    end)
  end

  defp entry_query(tenant_id, end_date, dimensions) do
    from(l in JournalEntryLine,
      join: e in JournalEntry,
      on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
      join: a in Account,
      on: a.id == l.account_id and a.tenant_id == ^tenant_id,
      where: l.tenant_id == ^tenant_id and e.status in ^@gl_statuses,
      where: e.entry_date <= ^end_date,
      group_by: [
        e.id,
        e.entry_date,
        e.inserted_at,
        a.id,
        a.code,
        a.name,
        a.type,
        a.sub_type,
        a.slot,
        a.parent_account_id
      ],
      order_by: [asc: e.entry_date, asc: e.inserted_at, asc: e.id, asc: a.id],
      select: %{
        entry_id: e.id,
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
    |> DimensionFilter.apply_dimension_filter(dimensions)
  end

  defp entries(query, classify) do
    query
    |> Repo.stream(max_rows: 500)
    |> Stream.map(fn row ->
      row
      |> Map.put(:classification, classify.(row))
      |> Map.put(:amount, Decimal.sub(row.credit_total, row.debit_total))
    end)
    |> Stream.chunk_by(& &1.entry_id)
  end

  defp accumulate_entry([first | _] = rows, {clearing, movements, adjustments}, income_addbacks) do
    if cash_entry?(rows) and Enum.any?(rows, &Map.has_key?(clearing, &1.account_id)) do
      raise CashFlowClassificationError, entry_id: first.entry_id
    end

    case noncash_entry_movements(first.entry_id, rows) do
      [] ->
        {clearing, movements, adjustments}

      noncash ->
        movements = Enum.reduce(noncash, movements, &add_movement/2)
        adjustments = Enum.reduce(rows, adjustments, &add_adjustment(&1, &2, income_addbacks))
        {update_clearing(clearing, rows), movements, adjustments}
    end
  end

  defp add_movement(row, movements) do
    Map.update(movements, row.account_id, row.amount, &Decimal.add(&1, row.amount))
  end

  defp add_adjustment(row, adjustments, income_addbacks) do
    contribution =
      cond do
        row.account_type in ["revenue", "expense"] ->
          if MapSet.member?(income_addbacks, row.account_id), do: @zero, else: row.amount

        row.classification in [:operating, :non_cash_addback] ->
          row.amount

        true ->
          @zero
      end

    # Offset only amounts that otherwise contribute to the indirect total.
    # Excluded equity contributes nothing; an explicit P&L addback already
    # cancels its net-income contribution and must not be counted twice.
    adjusted = %{row | amount: Decimal.negate(contribution)}

    if Decimal.eq?(contribution, @zero) do
      adjustments
    else
      Map.update(adjustments, row.account_id, adjusted, fn previous ->
        %{previous | amount: Decimal.add(previous.amount, adjusted.amount)}
      end)
    end
  end

  defp update_clearing(clearing, rows) do
    rows
    |> Enum.filter(
      &(&1.account_type in ["asset", "liability"] and &1.classification == :operating)
    )
    |> Enum.reduce(clearing, fn row, acc ->
      amount = Decimal.add(Map.get(acc, row.account_id, @zero), row.amount)

      if Decimal.eq?(amount, @zero),
        do: Map.delete(acc, row.account_id),
        else: Map.put(acc, row.account_id, amount)
    end)
  end

  defp noncash_entry_movements(entry_id, rows) do
    nonoperating = Enum.filter(rows, &(&1.classification in [:investing, :financing]))

    cond do
      nonoperating == [] ->
        []

      cash_entry?(rows) ->
        validate_cash_categories!(entry_id, rows)
        []

      true ->
        # A dimension filter can select an incomplete entry. Do not interpret
        # that slice as proof that no cash was involved.
        total = Enum.reduce(rows, @zero, &Decimal.add(&1.amount, &2))

        unless Decimal.eq?(total, @zero),
          do: raise(CashFlowClassificationError, entry_id: entry_id)

        nonoperating
    end
  end

  defp cash_entry?(rows) do
    Enum.any?(rows, fn row ->
      row.classification == :cash and
        (not Decimal.eq?(row.debit_total, @zero) or not Decimal.eq?(row.credit_total, @zero))
    end)
  end

  defp validate_cash_categories!(entry_id, rows) do
    categories =
      rows
      |> Enum.reject(&(&1.classification == :cash or Decimal.eq?(&1.amount, @zero)))
      |> Enum.map(fn row ->
        if row.classification in [:investing, :financing],
          do: row.classification,
          else: :operating
      end)
      |> Enum.uniq()

    # A compound entry can represent either direct financing/noncash disposal
    # or separate cash transactions. The GL does not encode that allocation;
    # reconciliation of the net balance cannot decide it safely.
    if length(categories) > 1, do: raise(CashFlowClassificationError, entry_id: entry_id)
  end
end
