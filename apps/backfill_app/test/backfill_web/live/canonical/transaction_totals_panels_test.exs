# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.TransactionTotalsPanelsTest do
  use BackfillWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  @app_root Path.expand("../../../..", __DIR__)

  @detail_panels [
    {"invoice_live/page.html.heex", "invoice-detail-totals-panel"},
    {"quote_live/page.html.heex", "quote-detail-totals-panel"},
    {"sales_receipt_live/page.html.heex", "sales-receipt-detail-totals-panel"},
    {"refund_receipt_live/page.html.heex", "refund-receipt-detail-totals-panel"},
    {"vendor_bill_live/page.html.heex", "vendor-bill-detail-totals-panel"},
    {"purchase_order_live/page.html.heex", "purchase-order-detail-totals-panel"},
    {"expense_live/page.html.heex", "expense-detail-totals-panel"},
    {"deposit_live/page.html.heex", "deposit-detail-totals-panel"},
    {"bank_transfer_live/page.html.heex", "bank-transfer-detail-totals-panel"},
    {"payment_live/templates/payment_page.html.heex", "payment-detail-totals-panel"},
    {"bill_payment_live.ex", "bill-payment-detail-totals-panel"},
    {"payout_live/views.ex", "payout-detail-totals-panel"}
  ]

  for {path, panel_id} <- [
        {"/invoices/new", "invoice-totals-panel"},
        {"/quotes/new", "quote-form-totals-panel"},
        {"/sales-receipts/new", "sales-receipt-form-totals-panel"},
        {"/refund-receipts/new", "refund-receipt-form-totals-panel"},
        {"/credit-memos/new", "credit-memo-form-totals-panel"},
        {"/vendor-bills/new", "vendor-bill-form-totals-panel"},
        {"/vendor-credits/new", "vendor-credit-form-totals-panel"},
        {"/purchase-orders/new", "purchase-order-form-totals-panel"},
        {"/expenses/new", "expense-form-totals-panel"}
      ] do
    test "#{path} renders its draft totals in the mounted form", %{conn: conn} do
      {:ok, view, _html} = live(conn, unquote(path))
      assert has_element?(view, "form ##{unquote(panel_id)}", "Draft totals")
    end
  end

  test "saved-record details panes keep read-only totals panels wired" do
    for {file, panel_id} <- @detail_panels do
      source = live_source(file)

      assert source =~ "TransactionTotalsPanel.transaction_totals_panel"
      assert source =~ ~s(id="#{panel_id}")
      assert source =~ "variant={:details}"
    end
  end

  defp live_source(file) do
    @app_root
    |> Path.join("lib/backfill_web/live/canonical/#{file}")
    |> File.read!()
  end
end
