# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SavedViews.DatasetReportScopes do
  @moduledoc false

  alias Backfill.Ledger.Reports.BalanceSheet
  alias Backfill.Ledger.Reports.IncomeStatement
  alias Backfill.Ledger.Reports.TrialBalance

  def execute_trial_balance(filters, tenant_id) do
    with {:ok, as_of_date} <- parse_required_date(filters, "as_of_date", :as_of_date_required),
         {:ok, report} <- TrialBalance.generate(tenant_id, as_of_date) do
      rows =
        Enum.map(report.accounts, fn acct ->
          %{
            account_code: acct.account_code,
            account_name: acct.account_name,
            account_type: to_string(acct.type),
            debit_balance: decimal_to_string(acct.debit_balance),
            credit_balance: decimal_to_string(acct.credit_balance)
          }
        end)

      {:ok,
       %{
         rows: rows,
         total_count: length(rows),
         as_of_date: report.as_of_date,
         balanced: report.balanced?
       }}
    end
  end

  def execute_income_statement(filters, tenant_id) do
    with {:ok, start_date, end_date} <- parse_required_date_range(filters),
         {:ok, report} <- IncomeStatement.generate(tenant_id, start_date, end_date) do
      rows = flatten_income_statement_report(report)
      {:ok, %{rows: rows, total_count: length(rows)}}
    end
  end

  def execute_balance_sheet(filters, tenant_id) do
    with {:ok, as_of_date} <- parse_required_date(filters, "as_of_date", :as_of_date_required),
         {:ok, report} <- BalanceSheet.generate(tenant_id, as_of_date) do
      rows = flatten_balance_sheet_report(report)
      {:ok, %{rows: rows, total_count: length(rows)}}
    end
  end

  defp parse_required_date(filters, key, missing_error) do
    case Map.get(filters, key) do
      nil ->
        {:error, missing_error}

      value ->
        case Date.from_iso8601(value) do
          {:ok, date} -> {:ok, date}
          {:error, _} -> {:error, :invalid_date}
        end
    end
  end

  defp parse_required_date_range(filters) do
    with start_date when not is_nil(start_date) <- Map.get(filters, "start_date"),
         end_date when not is_nil(end_date) <- Map.get(filters, "end_date"),
         {:ok, parsed_start_date} <- Date.from_iso8601(start_date),
         {:ok, parsed_end_date} <- Date.from_iso8601(end_date) do
      {:ok, parsed_start_date, parsed_end_date}
    else
      nil -> {:error, :date_range_required}
      {:error, _} -> {:error, :invalid_date}
    end
  end

  defp flatten_income_statement_report(report) do
    revenue_rows =
      Enum.map(report.revenue_accounts || [], fn acct ->
        %{
          section: "Revenue",
          account_code: acct.account_code,
          account_name: acct.account_name,
          amount: decimal_to_string(acct.amount)
        }
      end)

    expense_rows =
      Enum.map(report.expense_accounts || [], fn acct ->
        %{
          section: "Expenses",
          account_code: acct.account_code,
          account_name: acct.account_name,
          amount: decimal_to_string(acct.amount)
        }
      end)

    summary_rows = [
      %{
        section: "Summary",
        account_code: "",
        account_name: "Total Revenue",
        amount: decimal_to_string(report.total_revenue)
      },
      %{
        section: "Summary",
        account_code: "",
        account_name: "Total Expenses",
        amount: decimal_to_string(report.total_expenses)
      },
      %{
        section: "Summary",
        account_code: "",
        account_name: "Net Income",
        amount: decimal_to_string(report.net_income)
      }
    ]

    revenue_rows ++ expense_rows ++ summary_rows
  end

  defp flatten_balance_sheet_report(report) do
    asset_rows =
      Enum.map(report.asset_accounts || [], fn acct ->
        %{
          section: "Assets",
          account_code: acct.account_code,
          account_name: acct.account_name,
          balance: decimal_to_string(acct.balance)
        }
      end)

    liability_rows =
      Enum.map(report.liability_accounts || [], fn acct ->
        %{
          section: "Liabilities",
          account_code: acct.account_code,
          account_name: acct.account_name,
          balance: decimal_to_string(acct.balance)
        }
      end)

    equity_rows =
      Enum.map(report.equity_accounts || [], fn acct ->
        %{
          section: "Equity",
          account_code: acct.account_code,
          account_name: acct.account_name,
          balance: decimal_to_string(acct.balance)
        }
      end)

    summary_rows = [
      %{
        section: "Summary",
        account_code: "",
        account_name: "Total Assets",
        balance: decimal_to_string(report.total_assets)
      },
      %{
        section: "Summary",
        account_code: "",
        account_name: "Total Liabilities",
        balance: decimal_to_string(report.total_liabilities)
      },
      %{
        section: "Summary",
        account_code: "",
        account_name: "Total Equity",
        balance: decimal_to_string(report.total_equity)
      }
    ]

    asset_rows ++ liability_rows ++ equity_rows ++ summary_rows
  end

  defp decimal_to_string(nil), do: ""
  defp decimal_to_string(%Decimal{} = d), do: Decimal.to_string(d)
  defp decimal_to_string(value), do: to_string(value)
end
