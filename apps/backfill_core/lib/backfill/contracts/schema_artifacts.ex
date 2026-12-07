# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.SchemaArtifacts do
  @moduledoc """
  Generated canonical schema artifacts backed by contract modules.

  This module is intentionally small and explicit. It covers the active
  contract-backed schema artifacts where the checked-in JSON schema under
  `priv/schemas/...` should be derived from contract authority rather than
  maintained as a parallel source of truth.
  """

  @type schema_name ::
          :account
          | :bank_account
          | :bank_transaction
          | :bank_transfer
          | :bill_payment
          | :credit_memo
          | :customer
          | :deposit
          | :expense
          | :inventory_adjustment
          | :item_receipt
          | :item
          | :invoice
          | :journal_entry
          | :payment
          | :purchase_order
          | :quote
          | :refund_receipt
          | :sales_receipt
          | :sales_order
          | :vendor
          | :vendor_bill
          | :vendor_credit

  @artifacts %{
    account: %{
      contract: Backfill.Contracts.Canonical.Account,
      path: "priv/schemas/finance/account/v1.json",
      title: "Account",
      id: "urn:backfill:schema:account:v1"
    },
    bank_account: %{
      contract: Backfill.Contracts.Surface.BankAccount,
      path: "priv/schemas/finance/bank_account/v1.json",
      title: "Bank Account",
      id: "urn:backfill:schema:bank_account:v1"
    },
    bank_transaction: %{
      contract: Backfill.Contracts.Surface.BankTransaction,
      path: "priv/schemas/finance/bank_transaction/v1.json",
      title: "Bank Transaction",
      id: "urn:backfill:schema:bank_transaction:v1"
    },
    bank_transfer: %{
      contract: Backfill.Contracts.Canonical.BankTransfer,
      path: "priv/schemas/finance/bank_transfer/v1.json",
      title: "Bank Transfer",
      id: "urn:backfill:schema:bank_transfer:v1"
    },
    bill_payment: %{
      contract: Backfill.Contracts.Canonical.BillPayment,
      path: "priv/schemas/finance/bill_payment/v1.json",
      title: "Bill Payment",
      id: "urn:backfill:schema:bill_payment:v1"
    },
    credit_memo: %{
      contract: Backfill.Contracts.Canonical.CreditMemo,
      path: "priv/schemas/finance/credit_memo/v1.json",
      title: "Credit Memo",
      id: "urn:backfill:schema:credit_memo:v1"
    },
    customer: %{
      contract: Backfill.Contracts.Canonical.Customer,
      path: "priv/schemas/finance/customer/v1.json",
      title: "Customer",
      id: "urn:backfill:schema:customer:v1"
    },
    deposit: %{
      contract: Backfill.Contracts.Canonical.Deposit,
      path: "priv/schemas/finance/deposit/v1.json",
      title: "Deposit",
      id: "urn:backfill:schema:deposit:v1"
    },
    expense: %{
      contract: Backfill.Contracts.Canonical.Expense,
      path: "priv/schemas/finance/expense/v1.json",
      title: "Expense",
      id: "urn:backfill:schema:expense:v1"
    },
    inventory_adjustment: %{
      contract: Backfill.Contracts.Canonical.InventoryAdjustment,
      path: "priv/schemas/finance/inventory_adjustment/v1.json",
      title: "Inventory Adjustment",
      id: "urn:backfill:schema:inventory_adjustment:v1"
    },
    item: %{
      contract: Backfill.Contracts.Surface.Item,
      path: "priv/schemas/finance/item/v1.json",
      title: "Item",
      id: "urn:backfill:schema:item:v1"
    },
    item_receipt: %{
      contract: Backfill.Contracts.Canonical.ItemReceipt,
      path: "priv/schemas/finance/item_receipt/v1.json",
      title: "Item Receipt",
      id: "urn:backfill:schema:item_receipt:v1"
    },
    invoice: %{
      contract: Backfill.Contracts.Canonical.Invoice,
      path: "priv/schemas/finance/invoice/v1.json",
      title: "Invoice",
      id: "urn:backfill:schema:invoice:v1"
    },
    journal_entry: %{
      contract: Backfill.Contracts.Canonical.JournalEntry,
      path: "priv/schemas/finance/journal_entry/v1.json",
      title: "Journal Entry",
      id: "urn:backfill:schema:journal_entry:v1"
    },
    payment: %{
      contract: Backfill.Contracts.Canonical.Payment,
      path: "priv/schemas/finance/payment/v1.json",
      title: "Payment",
      id: "urn:backfill:schema:payment:v1"
    },
    purchase_order: %{
      contract: Backfill.Contracts.Canonical.PurchaseOrder,
      path: "priv/schemas/finance/purchase_order/v1.json",
      title: "Purchase Order",
      id: "urn:backfill:schema:purchase_order:v1"
    },
    quote: %{
      contract: Backfill.Contracts.Canonical.Quote,
      path: "priv/schemas/finance/quote/v1.json",
      title: "Quote",
      id: "urn:backfill:schema:quote:v1"
    },
    refund_receipt: %{
      contract: Backfill.Contracts.Canonical.RefundReceipt,
      path: "priv/schemas/finance/refund_receipt/v1.json",
      title: "Refund Receipt",
      id: "urn:backfill:schema:refund_receipt:v1"
    },
    sales_receipt: %{
      contract: Backfill.Contracts.Canonical.SalesReceipt,
      path: "priv/schemas/finance/sales_receipt/v1.json",
      title: "Sales Receipt",
      id: "urn:backfill:schema:sales_receipt:v1"
    },
    sales_order: %{
      contract: Backfill.Contracts.Canonical.SalesOrder,
      path: "priv/schemas/finance/sales_order/v1.json",
      title: "Sales Order",
      id: "urn:backfill:schema:sales_order:v1"
    },
    vendor: %{
      contract: Backfill.Contracts.Canonical.Vendor,
      path: "priv/schemas/finance/vendor/v1.json",
      title: "Vendor",
      id: "urn:backfill:schema:vendor:v1"
    },
    vendor_bill: %{
      contract: Backfill.Contracts.Canonical.VendorBill,
      path: "priv/schemas/finance/vendor_bill/v1.json",
      title: "Vendor Bill",
      id: "urn:backfill:schema:vendor_bill:v1"
    },
    vendor_credit: %{
      contract: Backfill.Contracts.Canonical.VendorCredit,
      path: "priv/schemas/finance/vendor_credit/v1.json",
      title: "Vendor Credit",
      id: "urn:backfill:schema:vendor_credit:v1"
    }
  }

  def artifact_names do
    Map.keys(@artifacts)
  end

  def generated?(name) when is_atom(name) do
    Map.has_key?(@artifacts, name)
  end

  def definition!(name) when is_atom(name) do
    Map.fetch!(@artifacts, name)
  end

  def schema!(name) when is_atom(name) do
    definition = definition!(name)

    definition.contract.json_schema()
    |> Map.put("$schema", "http://json-schema.org/draft-07/schema#")
    |> Map.put("$id", definition.id)
    |> Map.put("title", definition.title)
  end

  def schema_path!(name) when is_atom(name) do
    Application.app_dir(:backfill_core, definition!(name).path)
  end

  def read!(name) when is_atom(name) do
    name
    |> schema_path!()
    |> File.read!()
    |> Jason.decode!()
  end

  def drift?(name) when is_atom(name) do
    read!(name) != schema!(name)
  end

  def write!(name) when is_atom(name) do
    path = schema_path!(name)

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, render!(name))

    path
  end

  def render!(name) when is_atom(name) do
    name
    |> schema!()
    |> canonical_json_value()
    |> Jason.encode_to_iodata!(pretty: true)
    |> IO.iodata_to_binary()
    |> Kernel.<>("\n")
  end

  defp canonical_json_value(value) when is_map(value) do
    value
    |> Enum.sort_by(fn {key, _value} -> to_string(key) end)
    |> Enum.map(fn {key, nested_value} -> {key, canonical_json_value(nested_value)} end)
    |> Jason.OrderedObject.new()
  end

  defp canonical_json_value(value) when is_list(value) do
    Enum.map(value, &canonical_json_value/1)
  end

  defp canonical_json_value(value), do: value
end
