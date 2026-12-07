# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.FinanceFixtures do
  @moduledoc """
  Test helpers for creating finance resources directly via Ash actions.

  These functions replicate the domain `define` macros that were removed
  to enforce reactor discipline in production code. Tests use these to
  create records without going through the reactor pipeline.
  """

  alias Backfill.Resources.Finance.{
    BillPayment,
    Class,
    CreditMemo,
    Location,
    DimensionDefinition,
    DimensionValue,
    Expense,
    Invoice,
    Payment,
    PurchaseOrder,
    Quote,
    RefundReceipt,
    SalesReceipt,
    VendorBill,
    VendorCredit
  }

  # ── Classes ──────────────────────────────────────────────────────────

  def create_class(attrs, opts \\ []) do
    Class
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_class!(attrs, opts \\ []) do
    Class
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_manual_class(attrs, opts \\ []) do
    Class
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_manual_class!(attrs, opts \\ []) do
    Class
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  # ── Locations ──────────────────────────────────────────────────────

  def create_location(attrs, opts \\ []) do
    Location
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_location!(attrs, opts \\ []) do
    Location
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_manual_location(attrs, opts \\ []) do
    Location
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_manual_location!(attrs, opts \\ []) do
    Location
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  # ── Dimension Definitions ──────────────────────────────────────────

  def create_dimension_definition(attrs, opts \\ []) do
    DimensionDefinition
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_dimension_definition!(attrs, opts \\ []) do
    DimensionDefinition
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  # ── Dimension Values ───────────────────────────────────────────────

  def create_dimension_value(attrs, opts \\ []) do
    DimensionValue
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_dimension_value!(attrs, opts \\ []) do
    DimensionValue
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  # ── Invoices ───────────────────────────────────────────────────────

  def create_canonical_invoice(attrs, opts \\ []) do
    Invoice
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_canonical_invoice!(attrs, opts \\ []) do
    Invoice
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  def ingest_canonical_invoice(attrs, opts \\ []) do
    Invoice
    |> Ash.Changeset.for_create(:ingest_invoice, attrs, opts)
    |> Ash.create(opts)
  end

  def ingest_canonical_invoice!(attrs, opts \\ []) do
    Invoice
    |> Ash.Changeset.for_create(:ingest_invoice, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_canonical_payment(attrs, opts \\ []) do
    Payment
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_canonical_payment!(attrs, opts \\ []) do
    Payment
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_expense(attrs, opts \\ []) do
    Expense
    |> Ash.Changeset.for_create(:create, Map.put_new(attrs, :currency, "USD"), opts)
    |> Ash.create(opts)
  end

  def create_expense!(attrs, opts \\ []) do
    Expense
    |> Ash.Changeset.for_create(:create, Map.put_new(attrs, :currency, "USD"), opts)
    |> Ash.create!(opts)
  end

  def create_quote(attrs, opts \\ []) do
    Quote
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_quote!(attrs, opts \\ []) do
    Quote
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  def ingest_quote(attrs, opts \\ []) do
    Quote
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def ingest_quote!(attrs, opts \\ []) do
    Quote
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_canonical_credit_memo(attrs, opts \\ []) do
    CreditMemo
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_canonical_credit_memo!(attrs, opts \\ []) do
    CreditMemo
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_refund_receipt(attrs, opts \\ []) do
    RefundReceipt
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_refund_receipt!(attrs, opts \\ []) do
    RefundReceipt
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_sales_receipt(attrs, opts \\ []) do
    SalesReceipt
    |> Ash.Changeset.for_create(:create, Map.put_new(attrs, :currency, "USD"), opts)
    |> Ash.create(opts)
  end

  def create_sales_receipt!(attrs, opts \\ []) do
    SalesReceipt
    |> Ash.Changeset.for_create(:create, Map.put_new(attrs, :currency, "USD"), opts)
    |> Ash.create!(opts)
  end

  def ingest_sales_receipt(attrs, opts \\ []) do
    SalesReceipt
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def ingest_sales_receipt!(attrs, opts \\ []) do
    SalesReceipt
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_canonical_vendor_bill(attrs, opts \\ []) do
    VendorBill
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_canonical_vendor_bill!(attrs, opts \\ []) do
    VendorBill
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_canonical_bill_payment(attrs, opts \\ []) do
    BillPayment
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def create_canonical_bill_payment!(attrs, opts \\ []) do
    BillPayment
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_purchase_order(attrs, opts \\ []) do
    PurchaseOrder
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_purchase_order!(attrs, opts \\ []) do
    PurchaseOrder
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  def ingest_purchase_order(attrs, opts \\ []) do
    PurchaseOrder
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def ingest_purchase_order!(attrs, opts \\ []) do
    PurchaseOrder
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end

  def create_vendor_credit(attrs, opts \\ []) do
    VendorCredit
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create(opts)
  end

  def create_vendor_credit!(attrs, opts \\ []) do
    VendorCredit
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
  end

  def ingest_vendor_credit(attrs, opts \\ []) do
    VendorCredit
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
  end

  def ingest_vendor_credit!(attrs, opts \\ []) do
    VendorCredit
    |> Ash.Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create!(opts)
  end
end
