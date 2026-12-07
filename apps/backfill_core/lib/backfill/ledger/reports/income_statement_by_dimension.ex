# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.IncomeStatementByDimension do
  @moduledoc """
  Dimension-based Income Statement (P&L) report generator.

  Generates income statements grouped by a specific dimension such as class,
  location, or any custom dimension key. This enables analysis of
  profitability across different segments of the business.

  ## Example

      # P&L by location
      IncomeStatementByDimension.generate(tenant_id, ~D[2025-01-01], ~D[2025-01-31], "location")

      # P&L by class with comparative period
      IncomeStatementByDimension.generate(tenant_id, ~D[2025-01-01], ~D[2025-01-31], "class",
        comparative_start_date: ~D[2024-01-01],
        comparative_end_date: ~D[2024-01-31]
      )
  """

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.CurrencyResolution
  alias Backfill.Ledger.Reports.AccountingMethod
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @gl_statuses [:posted, :pending_reversal, :reversed]
  @revenue_types ["revenue"]
  @expense_types ["expense"]

  @doc """
  Generate income statements grouped by the specified dimension.

  ## Parameters

    * `tenant_id` - The tenant ID
    * `start_date` - Period start date
    * `end_date` - Period end date
    * `dimension_key` - The dimension key to group by (e.g., "class", "location")
    * `opts` - Options (see below)

  ## Options

    * `:comparative_start_date` - Start date for comparative period
    * `:comparative_end_date` - End date for comparative period

  ## Returns

  A map with:
    * `:tenant_id` - The tenant ID
    * `:start_date` - Period start date
    * `:end_date` - Period end date
    * `:dimension_key` - The dimension key used for grouping
    * `:segments` - List of segment reports, each containing:
      * `:dimension_value` - The value of the dimension (or "Unallocated" for entries without the dimension)
      * `:revenue` - List of revenue account rows
      * `:expenses` - List of expense account rows
      * `:total_revenue` - Sum of all revenue
      * `:total_expenses` - Sum of all expenses
      * `:net_income` - Revenue minus expenses
      * `:comparative` - Optional comparative period data (same structure)
    * `:totals` - Consolidated totals across all segments
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, dimension_key, opts \\ [])
      when is_binary(tenant_id) and is_binary(dimension_key) do
    AccountingMethod.resolve!(opts)
    comparative_start = Keyword.get(opts, :comparative_start_date)
    comparative_end = Keyword.get(opts, :comparative_end_date)

    TenantContext.with(tenant_id, fn ->
      CurrencyResolution.ensure_resolved!(tenant_id, start_date, end_date)

      if comparative_start && comparative_end do
        CurrencyResolution.ensure_resolved!(tenant_id, comparative_start, comparative_end)
      end

      # A segment belongs in a comparison even when it has no current activity.
      current_values = fetch_dimension_values(tenant_id, start_date, end_date, dimension_key)

      comparative_values =
        if comparative_start && comparative_end do
          fetch_dimension_values(tenant_id, comparative_start, comparative_end, dimension_key)
        else
          []
        end

      dimension_values =
        (current_values ++ comparative_values)
        |> Enum.uniq()
        |> Enum.sort_by(fn
          nil -> {1, ""}
          value -> {0, value}
        end)

      # Generate segment reports for each dimension value
      segments =
        Enum.map(dimension_values, fn dim_value ->
          build_segment(
            tenant_id,
            start_date,
            end_date,
            dimension_key,
            dim_value,
            comparative_start,
            comparative_end
          )
        end)

      # Calculate consolidated totals
      totals = calculate_totals(segments)

      %{
        tenant_id: tenant_id,
        start_date: start_date,
        end_date: end_date,
        dimension_key: dimension_key,
        segments: segments,
        totals: totals
      }
    end)
  end

  defp build_segment(
         tenant_id,
         start_date,
         end_date,
         dimension_key,
         dim_value,
         comparative_start,
         comparative_end
       ) do
    current = build_segment_data(tenant_id, start_date, end_date, dimension_key, dim_value)

    comparative =
      if comparative_start && comparative_end do
        build_segment_data(
          tenant_id,
          comparative_start,
          comparative_end,
          dimension_key,
          dim_value
        )
      else
        nil
      end

    %{
      dimension_value: dim_value || "Unallocated",
      revenue: current.revenue,
      expenses: current.expenses,
      total_revenue: current.total_revenue,
      total_expenses: current.total_expenses,
      net_income: current.net_income,
      comparative: comparative
    }
  end

  defp fetch_dimension_values(tenant_id, start_date, end_date, dimension_key) do
    query =
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        left_join: a in Account,
        on: a.id == l.account_id,
        where: l.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date >= ^start_date,
        where: e.entry_date <= ^end_date,
        where: a.type in ^(@revenue_types ++ @expense_types),
        select: fragment("DISTINCT NULLIF(?->>?, '')", l.dimensions, ^dimension_key)
      )

    Repo.all(query)
  end

  defp build_segment_data(tenant_id, start_date, end_date, dimension_key, dimension_value) do
    revenue_rows =
      fetch_rows(tenant_id, start_date, end_date, @revenue_types, dimension_key, dimension_value)

    expense_rows =
      fetch_rows(tenant_id, start_date, end_date, @expense_types, dimension_key, dimension_value)

    total_revenue = sum_amounts(revenue_rows)
    total_expenses = sum_amounts(expense_rows)
    net_income = Decimal.sub(total_revenue, total_expenses)

    %{
      revenue: revenue_rows,
      expenses: expense_rows,
      total_revenue: total_revenue,
      total_expenses: total_expenses,
      net_income: net_income
    }
  end

  defp fetch_rows(tenant_id, start_date, end_date, account_types, dimension_key, dimension_value) do
    base_query =
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        left_join: a in Account,
        on: a.id == l.account_id,
        where: l.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date >= ^start_date,
        where: e.entry_date <= ^end_date,
        where: a.type in ^account_types,
        group_by: [a.id, a.code, a.name, a.type],
        order_by: [asc: a.code, asc: a.name],
        select: %{
          account_id: a.id,
          account_code: a.code,
          account_name: a.name,
          account_type: a.type,
          debit_total: fragment("COALESCE(SUM(?), 0)", l.functional_debit_amount),
          credit_total: fragment("COALESCE(SUM(?), 0)", l.functional_credit_amount)
        }
      )

    # Apply dimension filter
    query =
      if is_nil(dimension_value) do
        from([l, e, a] in base_query,
          where:
            is_nil(fragment("?->>?", l.dimensions, ^dimension_key)) or
              fragment("?->>?", l.dimensions, ^dimension_key) == ""
        )
      else
        from([l, e, a] in base_query,
          where: fragment("?->>?", l.dimensions, ^dimension_key) == ^dimension_value
        )
      end

    query
    |> Repo.all()
    |> Enum.map(fn row ->
      debit_total = ensure_decimal(row.debit_total)
      credit_total = ensure_decimal(row.credit_total)

      # For revenue: credits increase, debits decrease -> net = credits - debits
      # For expense: debits increase, credits decrease -> net = debits - credits
      amount =
        if row.account_type in @revenue_types do
          Decimal.sub(credit_total, debit_total)
        else
          Decimal.sub(debit_total, credit_total)
        end

      Map.merge(row, %{
        debit_total: debit_total,
        credit_total: credit_total,
        amount: amount
      })
    end)
  end

  defp calculate_totals(segments) do
    total_revenue =
      Enum.reduce(segments, Decimal.new(0), fn segment, acc ->
        Decimal.add(acc, segment.total_revenue)
      end)

    total_expenses =
      Enum.reduce(segments, Decimal.new(0), fn segment, acc ->
        Decimal.add(acc, segment.total_expenses)
      end)

    net_income = Decimal.sub(total_revenue, total_expenses)

    %{
      total_revenue: total_revenue,
      total_expenses: total_expenses,
      net_income: net_income
    }
  end

  defp sum_amounts(rows) do
    Enum.reduce(rows, Decimal.new(0), fn row, acc ->
      Decimal.add(acc, row.amount)
    end)
  end

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(nil), do: Decimal.new(0)
  defp ensure_decimal(other), do: Decimal.new(other)
end
