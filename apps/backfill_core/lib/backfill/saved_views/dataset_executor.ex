# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SavedViews.DatasetExecutor do
  @moduledoc """
  Executes saved views and returns structured data for the Dataset API.

  Provides query execution, JSON Schema generation, and CSV conversion
  for each SavedView scope. Used by external tools (Google Sheets,
  Aleph/Mosaic, notebooks) to consume Backfill data.
  """

  alias Backfill.Repo
  alias Backfill.SavedViews.DatasetComplexScopes
  alias Backfill.SavedViews.DatasetProjectionFilters
  alias Backfill.SavedViews.DatasetProjectionScopes
  alias Backfill.SavedViews.DatasetReportScopes
  alias Backfill.SavedViews.DatasetScopeRegistry

  @default_limit 100
  @max_limit 1000
  @export_max_limit 10_000

  @doc """
  Executes a saved view and returns structured data.

  Returns `{:ok, %{rows: [...], total_count: n}}` on success.

  Options:
    - `:limit` - Maximum rows to return (default: 100, max: 1000 for API, 10000 for exports)
    - `:offset` - Number of rows to skip (default: 0)
    - `:for_export` - If true, allows higher limit for CSV exports (default: false)
  """
  def execute(%{scope: scope} = view, tenant_id, opts \\ []) do
    max_limit = if Keyword.get(opts, :for_export, false), do: @export_max_limit, else: @max_limit
    limit = min(Keyword.get(opts, :limit, @default_limit), max_limit)
    offset = Keyword.get(opts, :offset, 0)

    Repo.with_tenant(tenant_id, fn ->
      execute_scope(scope, view.filters, tenant_id, limit, offset)
    end)
  end

  @doc """
  Returns JSON Schema for a given scope.
  """
  def json_schema_for_scope(scope), do: DatasetScopeRegistry.json_schema_for_scope(scope)

  defp execute_scope(scope, filters, tenant_id, limit, offset) do
    case DatasetScopeRegistry.scope_mode(scope) do
      :paged ->
        scope_executors()
        |> Map.fetch!(scope)
        |> then(& &1.(filters, tenant_id, limit, offset))

      :report ->
        scope_executors()
        |> Map.fetch!(scope)
        |> then(& &1.(filters, tenant_id))

      :unsupported ->
        {:error, :unsupported_scope}
    end
  end

  defp scope_executors do
    %{
      documents: &DatasetComplexScopes.execute_documents/4,
      ledger_entries: &DatasetComplexScopes.execute_ledger_entries/4,
      ledger_trial_balance: &DatasetReportScopes.execute_trial_balance/2,
      ledger_income_statement: &DatasetReportScopes.execute_income_statement/2,
      ledger_balance_sheet: &DatasetReportScopes.execute_balance_sheet/2,
      invoices: &DatasetComplexScopes.execute_invoices/4,
      quotes: projection_scope_executor(:quotes, &DatasetProjectionFilters.apply_quote_filters/2),
      credit_memos: &DatasetComplexScopes.execute_credit_memos/4,
      payments: &DatasetComplexScopes.execute_payments/4,
      refund_receipts: &DatasetComplexScopes.execute_refund_receipts/4,
      bill_payments: &DatasetComplexScopes.execute_bill_payments/4,
      transfers: &DatasetComplexScopes.execute_transfers/4,
      deposits: &DatasetComplexScopes.execute_deposits/4,
      sales_receipts: &DatasetComplexScopes.execute_sales_receipts/4,
      purchase_orders:
        projection_scope_executor(
          :purchase_orders,
          &DatasetProjectionFilters.apply_purchase_order_filters/2
        ),
      vendor_bills: &DatasetComplexScopes.execute_vendor_bills/4,
      vendor_credits:
        projection_scope_executor(
          :vendor_credits,
          &DatasetProjectionFilters.apply_vendor_credit_filters/2
        ),
      expenses: &DatasetComplexScopes.execute_expenses/4,
      customers:
        projection_scope_executor(:customers, &DatasetProjectionFilters.apply_customer_filters/2),
      vendors:
        projection_scope_executor(:vendors, &DatasetProjectionFilters.apply_vendor_filters/2),
      accounts:
        projection_scope_executor(:accounts, &DatasetProjectionFilters.apply_account_filters/2),
      sales_orders:
        projection_scope_executor(
          :sales_orders,
          &DatasetProjectionFilters.apply_sales_order_filters/2
        ),
      items: projection_scope_executor(:items, &DatasetProjectionFilters.apply_item_filters/2)
    }
  end

  defp projection_scope_executor(scope, filter_fun) do
    fn filters, tenant_id, limit, offset ->
      DatasetProjectionScopes.execute(scope, tenant_id, filters, limit, offset, filter_fun)
    end
  end

  @doc """
  Converts rows to CSV string for a given scope.
  """
  def to_csv(scope, rows) do
    headers = csv_headers_for_scope(scope)

    data_rows =
      Enum.map(rows, fn row ->
        row_values = Enum.map(headers, &value_for_header(row, &1))
        Backfill.Csv.encode_row(row_values)
      end)

    [Backfill.Csv.encode_row(headers) | data_rows]
    |> Enum.join("\n")
  end

  # ============================================================================
  # CSV Helpers
  # ============================================================================

  defp csv_headers_for_scope(scope), do: DatasetScopeRegistry.csv_headers_for_scope(scope)

  defp value_for_header(row, header) do
    case Map.fetch(row, header) do
      {:ok, value} -> csv_value(value)
      :error -> row |> Map.get(existing_atom(header)) |> csv_value()
    end
  end

  defp csv_value(value) when is_list(value), do: Enum.join(value, "|")
  defp csv_value(value), do: value

  defp existing_atom(header) do
    String.to_existing_atom(header)
  rescue
    ArgumentError -> nil
  end
end
