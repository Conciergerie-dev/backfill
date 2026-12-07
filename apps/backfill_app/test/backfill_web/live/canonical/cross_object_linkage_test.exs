# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.CrossObjectLinkageTest do
  @moduledoc """
  Tests for cross-object linkage workflows:
  - Sales Receipt → Refund Receipt (prefill + action button)
  - Invoice → Credit Memo (prefill + action button)
  - Action button visibility on source document detail panes
  """
  use BackfillWeb.ConnCase

  import Backfill.FinanceFixtures
  import Phoenix.LiveViewTest

  alias Backfill.Documents.Versioning
  alias Backfill.Domains.{Finance, Ledger, Procurement}
  alias Backfill.Inbound.Finance.{CreditMemoWorkflow, RefundReceiptWorkflow}
  alias Backfill.Resources.Finance.Invoice

  setup [:register_and_log_in_user]

  # ── Fixtures ──────────────────────────────────────────────────────────

  defp create_approved_sales_receipt(%{tenant: tenant}) do
    {:ok, receipt} =
      create_sales_receipt(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "sr-#{System.unique_integer([:positive])}",
          document_type: "finance.sales_receipt.manual",
          currency: "USD",
          total_amount: Decimal.new("250.00"),
          receipt_date: ~D[2026-04-01],
          approval_status: :approved,
          customer_name: "Linkage Test Customer"
        },
        tenant: tenant.id
      )

    {:ok, sales_receipt: receipt}
  end

  defp create_draft_sales_receipt(%{tenant: tenant}) do
    {:ok, receipt} =
      create_sales_receipt(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "sr-draft-#{System.unique_integer([:positive])}",
          document_type: "finance.sales_receipt.manual",
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          receipt_date: ~D[2026-04-01],
          approval_status: :draft,
          customer_name: "Draft Customer"
        },
        tenant: tenant.id
      )

    {:ok, draft_sales_receipt: receipt}
  end

  defp create_approved_invoice(%{tenant: tenant}) do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cust-link-#{System.unique_integer([:positive])}",
            "name" => "Invoice Linkage Customer",
            "email" => "linkage@example.com"
          }
        },
        tenant: tenant.id
      )

    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-#{System.unique_integer([:positive])}",
          document_type: "invoice",
          document_number: "INV-LINK-001",
          customer_id: customer.id,
          approval_status: :approved,
          payment_status: :unpaid,
          currency: "USD",
          total_amount: Decimal.new("750.00"),
          balance_due: Decimal.new("750.00"),
          amount_paid: Decimal.new("0"),
          document_date: Date.utc_today(),
          recorded_at: DateTime.utc_now()
        },
        tenant: tenant.id
      )

    {:ok, invoice: invoice, customer: customer}
  end

  defp create_draft_invoice(%{tenant: tenant}) do
    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-draft-#{System.unique_integer([:positive])}",
          document_type: "invoice",
          document_number: "INV-DRAFT-001",
          approval_status: :draft,
          currency: "USD",
          total_amount: Decimal.new("400.00"),
          document_date: Date.utc_today(),
          recorded_at: DateTime.utc_now()
        },
        tenant: tenant.id
      )

    {:ok, draft_invoice: invoice}
  end

  defp legacy_refund_receipt_fixture(tenant, attrs) do
    source_id = Map.fetch!(attrs, :source_id)

    {:ok, %{document_id: receipt_id}} =
      RefundReceiptWorkflow.process(tenant, %{
        "source_system" => "manual",
        "source_id" => source_id,
        "refund_id" => source_id,
        "currency" => Map.get(attrs, :currency, "USD"),
        "total_amount" => attrs |> Map.fetch!(:total_amount) |> Decimal.to_string(),
        "refund_date" =>
          attrs
          |> Map.fetch!(:refund_date)
          |> DateTime.new!(~T[00:00:00], "Etc/UTC")
          |> DateTime.to_iso8601(),
        "status" => attrs |> Map.fetch!(:status) |> to_string()
      })

    {:ok,
     Procurement.get_canonical_refund_receipt!(receipt_id,
       tenant: tenant.id,
       authorize?: false
     )}
  end

  # ── Sales Receipt → Refund Receipt ────────────────────────────────────

  describe "Sales Receipt → Refund Receipt: action button" do
    setup [:create_approved_sales_receipt]

    test "shows Refund button on approved sales receipt", %{
      conn: conn,
      sales_receipt: receipt
    } do
      {:ok, view, _html} = live(conn, ~p"/sales-receipts/#{receipt.id}")

      html = render(view)
      assert html =~ "Refund"
      assert html =~ "from_sales_receipt"
    end
  end

  describe "Sales Receipt → Refund Receipt: button hidden on non-approved" do
    setup [:create_draft_sales_receipt]

    test "hides Refund button on draft sales receipt", %{
      conn: conn,
      draft_sales_receipt: receipt
    } do
      {:ok, view, _html} = live(conn, ~p"/sales-receipts/#{receipt.id}")

      html = render(view)
      refute html =~ "from_sales_receipt"
    end
  end

  describe "Sales Receipt → Refund Receipt: prefill" do
    setup [:create_approved_sales_receipt]

    test "prefills refund receipt form from sales receipt", %{
      conn: conn,
      sales_receipt: receipt
    } do
      {:ok, _view, html} =
        live(conn, ~p"/refund-receipts/new?from_sales_receipt=#{receipt.id}")

      # Status should be "succeeded" for manual refunds
      assert html =~ "succeeded" or html =~ "Succeeded"
      # Reason should be prefilled
      assert html =~ "requested_by_customer"
      # Total amount from the sales receipt should appear in the line item
      assert html =~ "250"
      # Should be on the new form
      assert html =~ "Refund Receipt" or html =~ "refund"
    end
  end

  # ── Refund Receipt: status transitions ──────────────────────────────────

  describe "Refund Receipt: status transitions" do
    test "shows Complete and Cancel buttons on pending refund receipt", %{
      conn: conn,
      tenant: tenant
    } do
      {:ok, receipt} =
        legacy_refund_receipt_fixture(tenant, %{
          source_id: "rr-pending-#{System.unique_integer([:positive])}",
          currency: "USD",
          total_amount: Decimal.new("50.00"),
          refund_date: ~D[2026-04-01],
          status: :pending
        })

      {:ok, view, _html} = live(conn, ~p"/refund-receipts/#{receipt.id}")

      html = render(view)
      assert html =~ "Complete"
      assert html =~ "Cancel"
    end

    test "complete transitions pending to succeeded", %{conn: conn, tenant: tenant} do
      {:ok, receipt} =
        legacy_refund_receipt_fixture(tenant, %{
          source_id: "rr-complete-#{System.unique_integer([:positive])}",
          currency: "USD",
          total_amount: Decimal.new("75.00"),
          refund_date: ~D[2026-04-01],
          status: :pending
        })

      {:ok, view, _html} = live(conn, ~p"/refund-receipts/#{receipt.id}")

      render_click(view, "complete_refund", %{"id" => receipt.id})

      # Verify the status changed in the database
      {:ok, updated} =
        Backfill.Domains.Procurement.get_canonical_refund_receipt(receipt.id,
          tenant: tenant.id
        )

      assert updated.status == :succeeded
    end

    test "cancel transitions pending to canceled", %{conn: conn, tenant: tenant} do
      {:ok, receipt} =
        legacy_refund_receipt_fixture(tenant, %{
          source_id: "rr-cancel-#{System.unique_integer([:positive])}",
          currency: "USD",
          total_amount: Decimal.new("60.00"),
          refund_date: ~D[2026-04-01],
          status: :pending
        })

      {:ok, view, _html} = live(conn, ~p"/refund-receipts/#{receipt.id}")

      render_click(view, "cancel_refund", %{"id" => receipt.id})

      # Verify the status changed in the database
      {:ok, updated} =
        Backfill.Domains.Procurement.get_canonical_refund_receipt(receipt.id,
          tenant: tenant.id
        )

      assert updated.status == :canceled
    end

    test "hides Complete/Cancel buttons on succeeded refund receipt", %{
      conn: conn,
      tenant: tenant
    } do
      {:ok, receipt} =
        legacy_refund_receipt_fixture(tenant, %{
          source_id: "rr-done-#{System.unique_integer([:positive])}",
          currency: "USD",
          total_amount: Decimal.new("90.00"),
          refund_date: ~D[2026-04-01],
          status: :succeeded
        })

      {:ok, view, _html} = live(conn, ~p"/refund-receipts/#{receipt.id}")

      html = render(view)
      refute html =~ "complete_refund"
      refute html =~ "cancel_refund"
    end
  end

  # ── Invoice → Credit Memo ─────────────────────────────────────────────

  describe "Invoice → Credit Memo: action button" do
    setup [:create_approved_invoice]

    test "shows Issue Credit button on approved invoice", %{conn: conn, invoice: invoice} do
      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      html = render(view)
      assert html =~ "Issue Credit"
      assert html =~ "from_invoice"
    end
  end

  describe "Invoice → Credit Memo: button hidden on non-approved" do
    setup [:create_draft_invoice]

    test "hides Issue Credit button on draft invoice", %{conn: conn, draft_invoice: invoice} do
      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      html = render(view)
      refute html =~ "from_invoice"
    end
  end

  describe "Invoice → Credit Memo: prefill" do
    setup [:create_approved_invoice]

    test "prefills credit memo form from invoice", %{conn: conn, invoice: invoice} do
      {:ok, _view, html} = live(conn, ~p"/credit-memos/new?from_invoice=#{invoice.id}")

      # Form should show with prefilled currency
      assert html =~ "USD"
      # Should be on the new form
      assert html =~ "Credit Memo" or html =~ "credit"
    end
  end

  # ── Invoice → Credit Memo: balance update ────────────────────────────

  describe "Invoice → Credit Memo: balance update" do
    setup [:create_approved_invoice]

    test "applying credit memo updates invoice balance_due", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice,
      customer: customer
    } do
      actor = conn.assigns.actor

      account =
        Ledger.create_canonical_account!(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "cm-link-account-#{Ecto.UUID.generate()}",
            name: "Credit memo linkage revenue",
            type: "revenue",
            sub_type: "sales",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, _invoice_version} =
        Versioning.create_version(invoice, "invoice", tenant.id,
          payload_map: %{
            "source_id" => invoice.source_id,
            "source_system" => invoice.source_system,
            "connection_id" => invoice.connection_id,
            "document_number" => invoice.document_number,
            "customer_id" => invoice.customer_id,
            "approval_status" => to_string(invoice.approval_status),
            "payment_status" => to_string(invoice.payment_status),
            "status" => to_string(invoice.approval_status),
            "currency" => invoice.currency,
            "total_amount" => Decimal.to_string(invoice.total_amount),
            "balance_due" => Decimal.to_string(invoice.balance_due),
            "amount_paid" => Decimal.to_string(invoice.amount_paid),
            "document_date" => Date.to_iso8601(invoice.document_date),
            "lines" => [],
            "metadata" => %{}
          }
        )

      create_key = "cm-link-#{Ecto.UUID.generate()}"
      line_key = Ecto.UUID.generate()

      assert {:ok, %{document_id: credit_memo_id}} =
               CreditMemoWorkflow.process(
                 tenant,
                 %{
                   "document_number" => create_key,
                   "customer_id" => customer.id,
                   "status" => "open",
                   "approval_status" => "approved",
                   "currency" => "USD",
                   "total_amount" => "300.00",
                   "subtotal" => "300.00",
                   "tax_amount" => "0",
                   "discount_amount" => "0",
                   "document_date" => Date.to_iso8601(Date.utc_today()),
                   "effective_date" => Date.to_iso8601(Date.utc_today()),
                   "issued_at" => DateTime.to_iso8601(DateTime.utc_now()),
                   "lines" => [
                     %{
                       "line_key" => line_key,
                       "line_ref" => line_key,
                       "line_type" => "product",
                       "description" => "Invoice linkage credit",
                       "amount" => "300.00",
                       "quantity" => "1",
                       "unit_amount" => "300.00",
                       "account_id" => account.id,
                       "dimensions" => %{},
                       "metadata" => %{}
                     }
                   ],
                   "metadata" => %{}
                 },
                 actor: actor,
                 actor_provenance: [
                   surface: :ui,
                   action: :create,
                   idempotency_key: create_key,
                   correlation_id: create_key,
                   executor_id: "CrossObjectLinkageTest:create"
                 ],
                 quarantine?: false
               )

      credit_memo =
        Procurement.get_canonical_credit_memo!(credit_memo_id,
          tenant: tenant.id,
          actor: actor
        )

      apply_key = "cm-link-apply-#{Ecto.UUID.generate()}"

      assert {:ok, _credit_memo} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 credit_memo,
                 %{invoice.id => Decimal.new("300.00")},
                 actor: actor,
                 actor_provenance: [
                   surface: :ui,
                   action: :apply,
                   target_document_id: credit_memo.id,
                   idempotency_scope: "credit_memo:ui:application",
                   idempotency_key: apply_key,
                   correlation_id: apply_key,
                   executor_id: "CrossObjectLinkageTest:apply"
                 ]
               )

      # Verify the invoice balance in the database
      updated_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated_invoice.balance_due, Decimal.new("450.00"))
      assert updated_invoice.payment_status == :partially_paid

      # Verify the invoice detail page shows the updated balance
      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "Balance Due"
      assert html =~ "450"
      assert html =~ "Paid"
      assert html =~ "300"
    end
  end
end
