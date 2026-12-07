# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SavedViews.DatasetScopeRegistry do
  @moduledoc false

  alias Backfill.Contracts.Surface.AccountProjectionMetadata
  alias Backfill.Contracts.Surface.BankTransferProjectionMetadata
  alias Backfill.Contracts.Surface.BillPaymentProjectionMetadata
  alias Backfill.Contracts.Surface.CreditMemoProjectionMetadata
  alias Backfill.Contracts.Surface.DepositProjectionMetadata
  alias Backfill.Contracts.Surface.ExpenseProjectionMetadata
  alias Backfill.Contracts.Surface.InvoiceProjectionMetadata
  alias Backfill.Contracts.Surface.PaymentProjectionMetadata
  alias Backfill.Contracts.Surface.SalesReceiptProjectionMetadata
  alias Backfill.Contracts.Surface.VendorBillProjectionMetadata
  alias Backfill.Contracts.Surface.CustomerProjectionMetadata
  alias Backfill.Contracts.Surface.ItemProjectionMetadata
  alias Backfill.Contracts.Surface.PurchaseOrderProjectionMetadata
  alias Backfill.Contracts.Surface.QuoteProjectionMetadata
  alias Backfill.Contracts.Surface.RefundReceiptProjectionMetadata
  alias Backfill.Contracts.Surface.SalesOrderProjectionMetadata
  alias Backfill.Contracts.Surface.VendorCreditProjectionMetadata
  alias Backfill.Contracts.Surface.VendorProjectionMetadata

  @projection_metadata_modules %{
    invoices: InvoiceProjectionMetadata,
    quotes: QuoteProjectionMetadata,
    credit_memos: CreditMemoProjectionMetadata,
    payments: PaymentProjectionMetadata,
    refund_receipts: RefundReceiptProjectionMetadata,
    bill_payments: BillPaymentProjectionMetadata,
    transfers: BankTransferProjectionMetadata,
    deposits: DepositProjectionMetadata,
    sales_receipts: SalesReceiptProjectionMetadata,
    purchase_orders: PurchaseOrderProjectionMetadata,
    vendor_bills: VendorBillProjectionMetadata,
    vendor_credits: VendorCreditProjectionMetadata,
    expenses: ExpenseProjectionMetadata,
    customers: CustomerProjectionMetadata,
    vendors: VendorProjectionMetadata,
    accounts: AccountProjectionMetadata,
    sales_orders: SalesOrderProjectionMetadata,
    items: ItemProjectionMetadata
  }

  @paged_scopes MapSet.new([
                  :documents,
                  :ledger_entries,
                  :invoices,
                  :quotes,
                  :credit_memos,
                  :payments,
                  :refund_receipts,
                  :bill_payments,
                  :transfers,
                  :deposits,
                  :sales_receipts,
                  :purchase_orders,
                  :vendor_bills,
                  :vendor_credits,
                  :expenses,
                  :customers,
                  :vendors,
                  :accounts,
                  :sales_orders,
                  :items
                ])

  @report_scopes MapSet.new([
                   :ledger_trial_balance,
                   :ledger_income_statement,
                   :ledger_balance_sheet
                 ])

  def json_schema_for_scope(:documents) do
    stringify_schema_keys(%{
      type: "array",
      items: %{
        type: "object",
        properties: %{
          id: %{type: "string", format: "uuid"},
          document_id: %{type: "string", format: "uuid"},
          type: %{type: "string"},
          subtype: %{type: "string"},
          status: %{type: "string"},
          total_amount: %{type: "string"},
          currency: %{type: "string"},
          document_date: %{type: "string", format: "date"},
          timestamp: %{type: "string", format: "date-time"}
        }
      }
    })
  end

  def json_schema_for_scope(:ledger_entries) do
    stringify_schema_keys(%{
      type: "array",
      items: %{
        type: "object",
        properties: %{
          id: %{type: "string", format: "uuid"},
          entry_date: %{type: "string", format: "date"},
          memo: %{type: "string"},
          status: %{type: "string"},
          primary_transaction_currency: %{type: "string"},
          transaction_currencies: %{type: "array", items: %{type: "string"}},
          functional_currency: %{type: "string"},
          functional_total_debits: %{type: "string"},
          functional_total_credits: %{type: "string"},
          currency_conversion_status: %{type: "string"},
          total_debits: %{
            type: "string",
            deprecated: true,
            description:
              "Deprecated legacy transaction-amount total; not additive across currencies"
          },
          total_credits: %{
            type: "string",
            deprecated: true,
            description:
              "Deprecated legacy transaction-amount total; not additive across currencies"
          }
        }
      }
    })
  end

  def json_schema_for_scope(:ledger_trial_balance) do
    stringify_schema_keys(%{
      type: "object",
      properties: %{
        as_of_date: %{type: "string", format: "date"},
        balanced: %{type: "boolean"},
        accounts: %{
          type: "array",
          items: %{
            type: "object",
            properties: %{
              account_code: %{type: "string"},
              account_name: %{type: "string"},
              account_type: %{type: "string"},
              debit_balance: %{type: "string"},
              credit_balance: %{type: "string"}
            }
          }
        }
      }
    })
  end

  def json_schema_for_scope(scope) do
    case projection_metadata_module_for_scope(scope) do
      nil -> %{"type" => "object"}
      metadata_module -> metadata_module.dataset_json_schema()
    end
  end

  def csv_headers_for_scope(:documents),
    do: [
      "id",
      "document_id",
      "type",
      "subtype",
      "status",
      "total_amount",
      "currency",
      "document_date",
      "timestamp"
    ]

  def csv_headers_for_scope(:ledger_entries),
    do: [
      "id",
      "entry_date",
      "memo",
      "status",
      "primary_transaction_currency",
      "transaction_currencies",
      "functional_currency",
      "functional_total_debits",
      "functional_total_credits",
      "currency_conversion_status",
      "total_debits",
      "total_credits"
    ]

  def csv_headers_for_scope(:ledger_trial_balance),
    do: ["account_code", "account_name", "account_type", "debit_balance", "credit_balance"]

  def csv_headers_for_scope(:ledger_income_statement),
    do: ["section", "account_code", "account_name", "amount"]

  def csv_headers_for_scope(:ledger_balance_sheet),
    do: ["section", "account_code", "account_name", "balance"]

  def csv_headers_for_scope(scope) do
    case projection_metadata_module_for_scope(scope) do
      nil -> []
      metadata_module -> metadata_module.csv_headers()
    end
  end

  def scope_mode(scope) do
    cond do
      MapSet.member?(@paged_scopes, scope) -> :paged
      MapSet.member?(@report_scopes, scope) -> :report
      true -> :unsupported
    end
  end

  defp projection_metadata_module_for_scope(scope) do
    Map.get(@projection_metadata_modules, scope)
  end

  defp stringify_schema_keys(%{} = value) do
    Map.new(value, fn {key, nested_value} ->
      {to_string(key), stringify_schema_keys(nested_value)}
    end)
  end

  defp stringify_schema_keys(list) when is_list(list) do
    Enum.map(list, &stringify_schema_keys/1)
  end

  defp stringify_schema_keys(value), do: value
end
