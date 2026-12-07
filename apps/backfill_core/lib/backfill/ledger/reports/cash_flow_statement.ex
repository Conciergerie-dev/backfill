# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CashFlowStatement do
  @moduledoc """
  Indirect-method Statement of Cash Flows report generator.

  The report starts from net income, adds non-cash adjustments, applies signed
  balance-sheet account deltas, and reconciles the resulting net cash movement
  to the actual change in cash/bank accounts.

  Account classifications and overrides are keyed by `account_id`; account codes
  are only included for display/export compatibility.
  """

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.Reports.{
    AccountBalances,
    AccountingMethod,
    CashFlowActivity,
    DimensionFilter,
    IncomeStatement
  }

  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @classification_values [
    :operating,
    :investing,
    :financing,
    :cash,
    :exclude,
    :non_cash_addback
  ]
  @gl_statuses [:posted, :pending_reversal, :reversed]
  @zero Decimal.new(0)

  @doc """
  Generate an indirect-method cash-flow statement for an inclusive date range.

  ## Options

    * `:accounting_method` - `:accrual` only (default); other methods raise `ArgumentError`
    * `:dimensions` - Map or keyword list of dimension filters
    * `:overrides` - `%{account_id => classification}` override map
    * `:assert_reconciled?` - Raise when the report does not reconcile (default: true)
    * `:include_credit_cards_as_cash` - Treat credit-card liabilities as cash-equivalents
  """
  def generate(tenant_id, %Date{} = start_date, %Date{} = end_date, opts \\ [])
      when is_binary(tenant_id) do
    if Date.compare(start_date, end_date) == :gt do
      raise ArgumentError, "cash flow statement start_date must be on or before end_date"
    end

    accounting_method = AccountingMethod.resolve!(opts)
    dimensions = Keyword.get(opts, :dimensions)
    option_overrides = opts |> Keyword.get(:overrides, %{}) |> normalize_overrides()
    assert_reconciled? = Keyword.get(opts, :assert_reconciled?, true)
    include_credit_cards_as_cash? = Keyword.get(opts, :include_credit_cards_as_cash, false)

    TenantContext.with(tenant_id, fn ->
      overrides =
        tenant_id
        |> fetch_tenant_overrides()
        |> Map.merge(option_overrides)

      income_statement =
        IncomeStatement.generate(tenant_id, start_date, end_date,
          accounting_method: accounting_method,
          dimensions: dimensions
        )

      opening_date = Date.add(start_date, -1)
      opening_rows = AccountBalances.as_of(tenant_id, opening_date, :all, dimensions)
      closing_rows = AccountBalances.as_of(tenant_id, end_date, :all, dimensions)
      snapshots = merge_snapshots(opening_rows, closing_rows)

      {beginning_cash, ending_cash} =
        cash_balances(snapshots, overrides, include_credit_cards_as_cash?)

      {noncash_movements, noncash_adjustments} =
        CashFlowActivity.noncash_movements(
          tenant_id,
          start_date,
          end_date,
          dimensions,
          &classify_for_report(&1, overrides, include_credit_cards_as_cash?),
          MapSet.new(for {id, :non_cash_addback} <- overrides, do: id)
        )

      sections =
        snapshots
        |> build_section_rows(overrides, include_credit_cards_as_cash?, noncash_movements)
        |> add_income_statement_addbacks(
          tenant_id,
          start_date,
          end_date,
          dimensions,
          overrides
        )

      sections =
        Enum.reduce(noncash_adjustments, sections, fn row, acc ->
          row = %{row | account_name: "Noncash change: #{row.account_name}"}

          append_section_row(
            acc,
            :non_cash_addback,
            build_report_row(row, :non_cash_addback, row.amount)
          )
        end)
        |> sort_section_rows()

      operating_total =
        @zero
        |> Decimal.add(income_statement.net_income)
        |> Decimal.add(sum_amounts(sections.operating.adjustments))
        |> Decimal.add(sum_amounts(sections.operating.working_capital))

      investing_total = sum_amounts(sections.investing.rows)
      financing_total = sum_amounts(sections.financing.rows)

      net_change_in_cash =
        operating_total
        |> Decimal.add(investing_total)
        |> Decimal.add(financing_total)

      actual_change_in_cash = Decimal.sub(ending_cash, beginning_cash)
      reconciliation_difference = Decimal.sub(net_change_in_cash, actual_change_in_cash)
      reconciled? = within_cent?(reconciliation_difference)

      report = %{
        tenant_id: tenant_id,
        functional_currency: income_statement.functional_currency,
        start_date: start_date,
        end_date: end_date,
        accounting_method: accounting_method,
        net_income: income_statement.net_income,
        operating: %{
          adjustments: sections.operating.adjustments,
          working_capital: sections.operating.working_capital,
          rows: sections.operating.adjustments ++ sections.operating.working_capital,
          total: operating_total
        },
        investing: %{rows: sections.investing.rows, total: investing_total},
        financing: %{rows: sections.financing.rows, total: financing_total},
        net_change_in_cash: net_change_in_cash,
        beginning_cash: beginning_cash,
        ending_cash: ending_cash,
        actual_change_in_cash: actual_change_in_cash,
        reconciled?: reconciled?,
        reconciliation_difference: reconciliation_difference,
        dimensions: normalize_dimensions(dimensions)
      }

      if assert_reconciled? and not reconciled? do
        raise ArgumentError,
              "cash flow statement does not reconcile: net_change=#{net_change_in_cash} actual_change=#{actual_change_in_cash} difference=#{reconciliation_difference}"
      end

      report
    end)
  end

  @doc """
  Classifies an account row into a Statement of Cash Flows bucket.

  Overrides are keyed by `account_id` and may use atom or string classification
  values. Account codes are intentionally ignored.
  """
  def classify_account(account, overrides \\ %{}) do
    account_id = string_field(account, :account_id)
    overrides = normalize_overrides(overrides)

    case Map.get(overrides, account_id) do
      nil -> default_classification(account)
      classification -> classification
    end
  end

  defp merge_snapshots(opening_rows, closing_rows) do
    opening_by_id = Map.new(opening_rows, &{&1.account_id, &1})
    closing_by_id = Map.new(closing_rows, &{&1.account_id, &1})

    opening_by_id
    |> Map.keys()
    |> Kernel.++(Map.keys(closing_by_id))
    |> Enum.uniq()
    |> Enum.map(fn account_id ->
      opening = Map.get(opening_by_id, account_id)
      closing = Map.get(closing_by_id, account_id)
      row = closing || opening
      opening_balance = balance_or_zero(opening)
      closing_balance = balance_or_zero(closing)

      row
      |> Map.put(:opening_balance, opening_balance)
      |> Map.put(:closing_balance, closing_balance)
      |> Map.put(:delta, Decimal.sub(closing_balance, opening_balance))
    end)
  end

  defp build_section_rows(snapshots, overrides, include_credit_cards_as_cash?, noncash_movements) do
    initial = %{
      operating: %{adjustments: [], working_capital: []},
      investing: %{rows: []},
      financing: %{rows: []}
    }

    snapshots
    |> Enum.reduce(initial, fn row, acc ->
      classification = classify_for_report(row, overrides, include_credit_cards_as_cash?)

      amount =
        row
        |> cash_effect(row.delta)
        |> Decimal.sub(Map.get(noncash_movements, row.account_id, @zero))

      cond do
        classification in [:cash, :exclude] ->
          acc

        Decimal.eq?(amount, @zero) ->
          acc

        true ->
          report_row = build_report_row(row, classification, amount)
          append_section_row(acc, classification, report_row)
      end
    end)
    |> sort_section_rows()
  end

  defp add_income_statement_addbacks(
         sections,
         tenant_id,
         start_date,
         end_date,
         dimensions,
         overrides
       ) do
    addbacks =
      fetch_income_statement_addbacks(tenant_id, start_date, end_date, dimensions, overrides)

    update_in(sections, [:operating, :adjustments], fn rows ->
      sort_rows(rows ++ addbacks)
    end)
  end

  defp append_section_row(acc, :operating, row) do
    update_in(acc, [:operating, :working_capital], &[row | &1])
  end

  defp append_section_row(acc, :non_cash_addback, row) do
    update_in(acc, [:operating, :adjustments], &[row | &1])
  end

  defp append_section_row(acc, :investing, row) do
    update_in(acc, [:investing, :rows], &[row | &1])
  end

  defp append_section_row(acc, :financing, row) do
    update_in(acc, [:financing, :rows], &[row | &1])
  end

  defp sort_section_rows(sections) do
    %{
      operating: %{
        adjustments: sort_rows(sections.operating.adjustments),
        working_capital: sort_rows(sections.operating.working_capital)
      },
      investing: %{rows: sort_rows(sections.investing.rows)},
      financing: %{rows: sort_rows(sections.financing.rows)}
    }
  end

  defp sort_rows(rows) do
    Enum.sort_by(rows, fn row ->
      {row.account_code || "", String.downcase(row.account_name || "")}
    end)
  end

  defp cash_balances(snapshots, overrides, include_credit_cards_as_cash?) do
    snapshots
    |> Enum.filter(fn row ->
      classify_for_report(row, overrides, include_credit_cards_as_cash?) == :cash
    end)
    |> Enum.reduce({@zero, @zero}, fn row, {beginning, ending} ->
      {
        Decimal.add(beginning, signed_cash_balance(row, row.opening_balance)),
        Decimal.add(ending, signed_cash_balance(row, row.closing_balance))
      }
    end)
  end

  defp signed_cash_balance(row, balance) do
    if account_type(row) == "liability" do
      Decimal.negate(balance)
    else
      balance
    end
  end

  defp classify_for_report(row, overrides, include_credit_cards_as_cash?) do
    account_id = string_field(row, :account_id)

    case Map.get(overrides, account_id) do
      nil ->
        if include_credit_cards_as_cash? and credit_card_account?(row) do
          :cash
        else
          default_classification(row)
        end

      classification ->
        classification
    end
  end

  defp default_classification(account) do
    cond do
      non_cash_addback_account?(account) ->
        :non_cash_addback

      asset_cash_account?(account) ->
        :cash

      true ->
        classify_by_type(account_type(account), account_sub_type(account), account_slot(account))
    end
  end

  defp classify_by_type("asset", "accounts_receivable", _slot), do: :operating
  defp classify_by_type("asset", _sub_type, slot) when slot == "ar", do: :operating
  defp classify_by_type("asset", "other_current_asset", _slot), do: :operating
  defp classify_by_type("asset", "fixed", _slot), do: :investing
  defp classify_by_type("asset", "other_asset", _slot), do: :investing
  defp classify_by_type("asset", _sub_type, _slot), do: :operating

  defp classify_by_type("liability", "accounts_payable", _slot), do: :operating
  defp classify_by_type("liability", _sub_type, slot) when slot == "ap", do: :operating
  defp classify_by_type("liability", "credit_card", _slot), do: :operating
  defp classify_by_type("liability", _sub_type, slot) when slot == "credit_card", do: :operating
  defp classify_by_type("liability", "other_current_liability", _slot), do: :operating
  defp classify_by_type("liability", "long_term", _slot), do: :financing
  defp classify_by_type("liability", _sub_type, _slot), do: :operating

  defp classify_by_type("equity", "owner_equity", _slot), do: :financing
  defp classify_by_type("equity", _sub_type, slot) when slot == "owner_equity", do: :financing
  defp classify_by_type("equity", "retained_earnings", _slot), do: :exclude
  defp classify_by_type("equity", "opening_balance", _slot), do: :exclude
  defp classify_by_type("equity", _sub_type, _slot), do: :financing

  defp classify_by_type("revenue", _sub_type, _slot), do: :exclude
  defp classify_by_type("expense", _sub_type, _slot), do: :exclude
  defp classify_by_type(_type, _sub_type, _slot), do: :exclude

  defp fetch_income_statement_addbacks(_tenant_id, _start_date, _end_date, _dimensions, overrides)
       when overrides == %{} do
    []
  end

  defp fetch_income_statement_addbacks(tenant_id, start_date, end_date, dimensions, overrides) do
    account_ids =
      overrides
      |> Enum.filter(fn {_account_id, classification} -> classification == :non_cash_addback end)
      |> Enum.map(fn {account_id, _classification} -> account_id end)

    fetch_income_statement_addbacks_for_ids(
      tenant_id,
      start_date,
      end_date,
      dimensions,
      account_ids
    )
  end

  defp fetch_income_statement_addbacks_for_ids(
         _tenant_id,
         _start_date,
         _end_date,
         _dimensions,
         []
       ),
       do: []

  defp fetch_income_statement_addbacks_for_ids(
         tenant_id,
         start_date,
         end_date,
         dimensions,
         account_ids
       ) do
    query =
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        join: a in Account,
        on: a.id == l.account_id,
        where: l.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date >= ^start_date,
        where: e.entry_date <= ^end_date,
        where: a.id in ^account_ids,
        where: a.type in ["revenue", "expense"],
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

    query
    |> DimensionFilter.apply_dimension_filter(dimensions)
    |> Repo.all()
    |> Enum.map(&build_income_statement_addback_row/1)
    |> Enum.reject(&Decimal.eq?(&1.amount, @zero))
    |> sort_rows()
  end

  defp build_income_statement_addback_row(row) do
    debit_total = ensure_decimal(row.debit_total)
    credit_total = ensure_decimal(row.credit_total)

    income_statement_amount =
      if row.account_type == "revenue" do
        Decimal.sub(credit_total, debit_total)
      else
        Decimal.sub(debit_total, credit_total)
      end

    addback_amount =
      if row.account_type == "revenue" do
        Decimal.negate(income_statement_amount)
      else
        income_statement_amount
      end

    row
    |> Map.put(:debit_total, debit_total)
    |> Map.put(:credit_total, credit_total)
    |> Map.put(:opening_balance, @zero)
    |> Map.put(:closing_balance, @zero)
    |> Map.put(:delta, @zero)
    |> build_report_row(:non_cash_addback, addback_amount)
  end

  defp fetch_tenant_overrides(tenant_id) do
    from(t in "tenants",
      where: t.id == type(^tenant_id, Ecto.UUID),
      select: t.calculation_settings
    )
    |> Repo.one()
    |> cash_flow_account_classifications()
    |> normalize_overrides()
  end

  defp cash_flow_account_classifications(%{} = settings) do
    Map.get(settings, "cash_flow_account_classifications") ||
      Map.get(settings, :cash_flow_account_classifications) ||
      %{}
  end

  defp cash_flow_account_classifications(_settings), do: %{}

  defp build_report_row(row, classification, amount) do
    %{
      account_id: row.account_id,
      account_code: row.account_code,
      account_name: row.account_name,
      account_type: row.account_type,
      account_sub_type: row.account_sub_type,
      account_slot: Map.get(row, :account_slot),
      parent_account_id: Map.get(row, :parent_account_id),
      section: classification,
      opening_balance: Map.get(row, :opening_balance, @zero),
      closing_balance: Map.get(row, :closing_balance, @zero),
      delta: Map.get(row, :delta, @zero),
      amount: amount
    }
  end

  defp cash_effect(row, delta) do
    if account_type(row) == "asset" do
      Decimal.negate(delta)
    else
      delta
    end
  end

  defp asset_cash_account?(account) do
    account_type(account) == "asset" and
      (account_sub_type(account) == "bank" or account_slot(account) in ["cash", "bank"])
  end

  defp credit_card_account?(account) do
    account_type(account) == "liability" and
      (account_sub_type(account) == "credit_card" or account_slot(account) == "credit_card")
  end

  defp non_cash_addback_account?(account) do
    name =
      (string_field(account, :account_name) || string_field(account, :name) || "")
      |> String.downcase()

    account_slot(account) in ["unrealized_fx_gain", "unrealized_fx_loss"] or
      String.contains?(name, "depreciation") or String.contains?(name, "amortization")
  end

  defp balance_or_zero(nil), do: @zero
  defp balance_or_zero(row), do: ensure_decimal(row.balance)

  defp sum_amounts(rows) do
    Enum.reduce(rows, @zero, fn row, acc ->
      Decimal.add(acc, row.amount)
    end)
  end

  defp within_cent?(amount) do
    case amount |> Decimal.abs() |> Decimal.compare(Decimal.new("0.01")) do
      :gt -> false
      _ -> true
    end
  end

  defp normalize_overrides(overrides) when is_map(overrides) do
    overrides
    |> Enum.reduce(%{}, fn {account_id, classification}, acc ->
      case normalize_classification(classification) do
        nil -> acc
        value -> Map.put(acc, to_string(account_id), value)
      end
    end)
  end

  defp normalize_overrides(_), do: %{}

  defp normalize_classification(value) when value in @classification_values, do: value

  defp normalize_classification(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.downcase()
    |> String.replace("-", "_")
    |> String.to_existing_atom()
    |> normalize_classification()
  rescue
    ArgumentError -> nil
  end

  defp normalize_classification(_), do: nil

  defp normalize_dimensions(nil), do: nil
  defp normalize_dimensions(dims) when dims == %{}, do: nil
  defp normalize_dimensions(dims) when dims == [], do: nil

  defp normalize_dimensions(dims) when is_list(dims) do
    Map.new(dims, fn {k, v} -> {to_string(k), v} end)
  end

  defp normalize_dimensions(dims) when is_map(dims), do: dims

  defp account_type(account),
    do: string_field(account, :account_type) || string_field(account, :type)

  defp account_sub_type(account) do
    string_field(account, :account_sub_type) || string_field(account, :sub_type)
  end

  defp account_slot(account),
    do: string_field(account, :account_slot) || string_field(account, :slot)

  defp string_field(account, key) when is_map(account) do
    value = Map.get(account, key) || Map.get(account, to_string(key))

    cond do
      is_binary(value) -> value
      is_atom(value) and not is_nil(value) -> Atom.to_string(value)
      is_nil(value) -> nil
      true -> to_string(value)
    end
  end

  defp string_field(_account, _key), do: nil

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(nil), do: @zero
  defp ensure_decimal(other), do: Decimal.new(other)
end
