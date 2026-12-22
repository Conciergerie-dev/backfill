# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLiveQontoTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.DocumentReviewFixtures
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.Accounts.Authentication
  alias Backfill.Actor
  alias Backfill.Documents.QontoAttachments
  alias Backfill.Domains.{Banking, Finance}
  alias Backfill.Finance.BankTransactionMutationService
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Repo
  alias Backfill.Resources.{Attachment, Upload}
  alias Backfill.Resources.Finance.{Account, Expense, VendorBill}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup [:register_and_log_in_user]

  setup %{tenant: tenant, user: user, tenant_user: tenant_user} do
    Repo.query!("UPDATE tenants SET functional_currency = 'EUR' WHERE id = $1", [
      Ecto.UUID.dump!(tenant.id)
    ])

    tenant = %{tenant | functional_currency: "EUR"}
    TenantsFixtures.create_default_chart(tenant.id)
    _conn = ConnectionDefaults.ensure_api_connection_id!(tenant)
    actor = Actor.new(user, tenant, tenant_user)
    token = Authentication.generate_session_token(user)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{
        "user_token" => token,
        "current_tenant_id" => tenant.id
      })

    bank_gl = account_by_slot!(tenant, "cash")
    expense_account = account_by_slot!(tenant, "expense")

    {:ok, bank_account} =
      Banking.ingest_bank_account(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-inbox-acc",
            "institution_name" => "Qonto",
            "name" => "Compte Qonto",
            "account_type" => "checking",
            "currency" => "EUR",
            "gl_account_id" => bank_gl.id
          }
        },
        tenant: tenant.id,
        authorize?: false
      )

    %{
      conn: conn,
      tenant: tenant,
      actor: actor,
      bank_account: bank_account,
      expense_account: expense_account
    }
  end

  test "Qonto receipt linked to a pending transaction defaults to Supplier bill, shows Qonto banner, and links transaction on submit",
       context do
    txn = create_bank_txn!(context, "-35.00", "EUR", "expense")

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 35.0,
      "payment_method" => "card"
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    # Pre-selected as Supplier bill instead of Expense
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/
    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ "OVH SAS"
    assert html =~ "Create Bill &amp; Match Payment"

    submit_html =
      view
      |> form("#doc-review-form", %{
        "merchant_name" => "Boulangerie",
        "receipt_date" => "2026-12-01",
        "receipt_total" => "35.00",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Bill created and matched to pending bank transaction"

    matched_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert matched_txn.transaction_type == "bill_payment"
    assert is_binary(matched_txn.metadata["matched_vendor_bill_id"])
  end

  test "Qonto invoice on posted Expense without VAT shows Attach to Expense banner/button and succeeds without expense account",
       context do
    txn = create_bank_txn!(context, "-48.00", "EUR", "expense")
    posted = post_expense!(context, txn)
    expense_id = posted.linked_document.id

    extracted = %{
      "document_type" => "invoice",
      "vendor_name" => "OVH",
      "customer_name" => context.tenant.name,
      "invoice_number" => "F-2026-88",
      "invoice_date" => "2026-12-01",
      "currency" => "EUR",
      "total_amount" => 48.0
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    # Deactivate all expense accounts to prove none is required for attachment-only
    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!(
        "UPDATE finance_accounts SET active = false WHERE tenant_id = $1 AND type = 'expense'",
        [Ecto.UUID.dump!(context.tenant.id)]
      )
    end)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ "Attach to Expense"
    refute html =~ "doc-review-expense-account"

    submit_html =
      view
      |> form("#doc-review-form", %{
        "vendor_name" => "OVH",
        "invoice_date" => "2026-12-01",
        "total_amount" => "48.00"
      })
      |> render_submit()

    assert submit_html =~ "Document attached to existing expense"

    assert count_records(context.tenant.id, VendorBill) == 0
    assert length(attachments(context.tenant.id, expense_id)) == 1

    assert is_binary(
             Finance.get_expense!(expense_id, tenant: context.tenant.id, authorize?: false).receipt_storage_path
           )
  end

  test "Qonto invoice with deductible VAT on posted Expense shows VAT switch banner/button and performs switch",
       context do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      %{"deduction" => "full"},
      Ecto.UUID.dump!(context.tenant.id)
    ])

    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    posted = post_expense!(context, txn)
    old_expense_id = posted.linked_document.id

    extracted = %{
      "document_type" => "invoice",
      "vendor_name" => "OVH",
      "customer_name" => context.tenant.name,
      "invoice_number" => "F-2026-99",
      "invoice_date" => "2026-12-01",
      "currency" => "EUR",
      "total_amount" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ "44566"
    assert html =~ "Replace Expense with Bill"

    submit_html =
      view
      |> form("#doc-review-form", %{
        "vendor_name" => "OVH",
        "invoice_date" => "2026-12-01",
        "total_amount" => "120.00",
        "subtotal" => "100.00",
        "tax_amount" => "20.00",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Expense replaced with supplier bill and VAT"

    assert Finance.get_expense!(old_expense_id, tenant: context.tenant.id, authorize?: false).approval_status ==
             :void

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.approval_status == :approved
    assert bill.payment_status == :paid
  end

  test "Qonto document with amount mismatch hides Qonto banner and keeps normal behavior",
       context do
    txn = create_bank_txn!(context, "-99.00", "EUR", "expense")

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 35.0
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, _view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    refute html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ ~r/id="doc-review-receipt-as-expense"[^>]*checked/
  end

  test "Qonto receipt on reconciled Expense with VAT and unset deduction attaches without blocking",
       context do
    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")

    %{bank_transaction: posted_txn, linked_document: %{id: expense_id}} =
      post_expense!(context, txn)

    Repo.transaction(fn ->
      Repo.query!("SELECT set_config('app.bank_transaction_mutation_projection', $1, true)", [
        posted_txn.id
      ])

      Repo.query!(
        "UPDATE finance_bank_transactions SET status = 'reconciled', reconciled_at = NOW() WHERE id = $1",
        [Ecto.UUID.dump!(posted_txn.id)]
      )
    end)

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ "Attach to Expense"
    refute html =~ "id=\"doc-review-expense-account\""

    view |> element("#doc-review-form") |> render_submit()

    assert count_records(context.tenant.id, VendorBill) == 0
    assert length(attachments(context.tenant.id, expense_id)) == 1
  end

  test "Qonto receipt on posted Expense with deductible VAT defaults to Supplier bill and switches",
       context do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      %{"deduction" => "full"},
      Ecto.UUID.dump!(context.tenant.id)
    ])

    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    %{bank_transaction: posted_txn} = post_expense!(context, txn)

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/
    assert html =~ "Replace Expense with Bill (VAT)"
    assert html =~ "id=\"doc-review-expense-account\""

    view
    |> form("#doc-review-form", %{"expense_account_id" => context.expense_account.id})
    |> render_submit()

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.approval_status == :approved
    assert bill.payment_status == :paid
  end

  test "Qonto receipt without extracted currency falls back to tenant functional currency when approved as supplier bill",
       context do
    txn = create_bank_txn!(context, "-42.50", "EUR", "expense")

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie Paris",
      "receipt_date" => "2026-12-01",
      "receipt_total" => 42.5
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/

    submit_html =
      view
      |> form("#doc-review-form", %{
        "merchant_name" => "Boulangerie Paris",
        "receipt_date" => "2026-12-01",
        "receipt_total" => "42.50",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Bill created"

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.currency == "EUR"
    assert bill.approval_status == :draft

    matched_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert matched_txn.transaction_type == "bill_payment"
    assert matched_txn.metadata["matched_vendor_bill_id"] == bill.id
  end

  test "Qonto receipt with empty currency string on non-EUR tenant uses tenant functional_currency",
       context do
    Repo.query!("UPDATE tenants SET functional_currency = 'USD' WHERE id = $1", [
      Ecto.UUID.dump!(context.tenant.id)
    ])

    tenant_usd = %{context.tenant | functional_currency: "USD"}
    txn = create_bank_txn!(context, "-33.00", "USD", "expense")

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "NYC Coffee",
      "receipt_date" => "2026-12-01",
      "currency" => "",
      "receipt_total" => 33.0
    }

    {task, _upload} = qonto_document_task!(tenant_usd, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    assert html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/

    submit_html =
      view
      |> form("#doc-review-form", %{
        "merchant_name" => "NYC Coffee",
        "receipt_date" => "2026-12-01",
        "receipt_total" => "33.00",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Bill created"

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.currency == "USD"
  end

  test "Qonto receipt switches to Supplier bill when OCR amount is corrected to match pending transaction",
       context do
    txn = create_bank_txn!(context, "-42.50", "EUR", "expense")

    # Initial OCR total (35.0) does not match the -42.50 Qonto transaction
    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 35.0
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    refute html =~ "id=\"doc-review-qonto-banner\""
    assert html =~ ~r/id="doc-review-receipt-as-expense"[^>]*checked/

    # Reviewer corrects the OCR total to match the Qonto transaction
    changed_html =
      view
      |> form("#doc-review-form", %{"receipt_total" => "42.50"})
      |> render_change()

    assert changed_html =~ "id=\"doc-review-qonto-banner\""
    assert changed_html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/

    submit_html =
      view
      |> form("#doc-review-form", %{
        "merchant_name" => "Boulangerie",
        "receipt_date" => "2026-12-01",
        "receipt_total" => "42.50",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Bill created"

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    matched_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert matched_txn.transaction_type == "bill_payment"
    assert matched_txn.metadata["matched_vendor_bill_id"] == bill.id
  end

  test "Qonto credit-card receipt in VAT switch succeeds even when receipt_as is Expense and no credit_card slot exists",
       context do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      %{"deduction" => "full"},
      Ecto.UUID.dump!(context.tenant.id)
    ])

    # Ensure tenant has no credit_card slot
    Repo.query!(
      "UPDATE finance_accounts SET slot = NULL WHERE tenant_id = $1 AND slot = 'credit_card'",
      [Ecto.UUID.dump!(context.tenant.id)]
    )

    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    %{bank_transaction: posted_txn} = post_expense!(context, txn)

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "payment_method" => "credit_card",
      "receipt_total" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

    {:ok, view, _html} = live(context.conn, ~p"/inbox?id=#{task.id}")

    # User switches radio to Expense; expense_account_field must stay visible for VAT switch
    switched_html =
      view
      |> form("#doc-review-form", %{"receipt_as" => "expense"})
      |> render_change()

    assert switched_html =~ "Replace Expense with Bill (VAT)"
    assert switched_html =~ "id=\"doc-review-expense-account\""

    submit_html =
      view
      |> form("#doc-review-form", %{"expense_account_id" => context.expense_account.id})
      |> render_submit()

    assert submit_html =~ "Expense replaced with supplier bill and VAT"

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.approval_status == :approved
    assert bill.payment_status == :paid
  end

  test "Qonto receipt respects manual Expense radio click on :link_pending without bouncing back",
       context do
    txn = create_bank_txn!(context, "-42.50", "EUR", "expense")

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 42.5
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/

    changed_html =
      view
      |> form("#doc-review-form", %{"receipt_as" => "expense"})
      |> render_change(%{"_target" => ["receipt_as"]})

    assert changed_html =~ ~r/id="doc-review-receipt-as-expense"[^>]*checked/
  end

  test "Qonto receipt in partial VAT handles exempt -> Expense click without bouncing and preserves taxed allocation on submit",
       context do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      %{"deduction" => "partial", "coefficient" => "50"},
      Ecto.UUID.dump!(context.tenant.id)
    ])

    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    %{bank_transaction: posted_txn} = post_expense!(context, txn)

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")
    assert html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/
    assert html =~ "Replace Expense with Bill (VAT)"

    # Switch allocation to exempt -> becomes attach_expense
    exempt_html =
      view
      |> form("#doc-review-form", %{"vat_allocation" => "exempt"})
      |> render_change(%{"_target" => ["vat_allocation"]})

    assert exempt_html =~ "Attach to Expense"

    # Clicking Expense radio must NOT bounce back to vendor_bill
    expense_html =
      view
      |> form("#doc-review-form", %{"receipt_as" => "expense"})
      |> render_change(%{"_target" => ["receipt_as"]})

    assert expense_html =~ ~r/id="doc-review-receipt-as-expense"[^>]*checked/

    # Choosing vat_allocation = taxed switches back to vendor_bill and preserves "taxed" on submit
    taxed_html =
      view
      |> form("#doc-review-form", %{"vat_allocation" => "taxed"})
      |> render_change(%{"_target" => ["vat_allocation"]})

    assert taxed_html =~ ~r/id="doc-review-receipt-as-vendor-bill"[^>]*checked/
    assert taxed_html =~ "Replace Expense with Bill (VAT)"

    submit_html =
      view
      |> form("#doc-review-form", %{
        "vat_allocation" => "taxed",
        "expense_account_id" => context.expense_account.id
      })
      |> render_submit()

    assert submit_html =~ "Expense replaced with supplier bill and VAT"

    [bill] =
      TenantRecords.all(
        context.tenant.id,
        from(b in VendorBill, where: b.tenant_id == ^context.tenant.id)
      )

    assert bill.metadata["vat_allocation"] == "taxed"
  end

  test "Qonto credit-card receipt with VAT and :unset setting reports VAT setting error even without credit_card slot",
       context do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      %{},
      Ecto.UUID.dump!(context.tenant.id)
    ])

    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!(
        "UPDATE finance_accounts SET slot = NULL WHERE tenant_id = $1 AND slot = 'credit_card'",
        [Ecto.UUID.dump!(context.tenant.id)]
      )
    end)

    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    %{bank_transaction: posted_txn} = post_expense!(context, txn)

    extracted = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "payment_method" => "credit_card",
      "receipt_total" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    }

    {task, _upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

    {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")
    assert html =~ ~r/id="doc-review-receipt-as-expense"[^>]*checked/

    submit_html =
      view
      |> form("#doc-review-form", %{})
      |> render_submit()

    assert has_element?(
             view,
             "#flash-error",
             "Choose whether this company deducts VAT in Settings"
           )

    refute submit_html =~ "Required expense account is unavailable"
    assert count_records(context.tenant.id, VendorBill) == 0
    assert count_records(context.tenant.id, Expense) == 1
  end

  test "Qonto receipt and invoice opened in :attach_expense refresh UI with account selector if unposted before submit",
       context do
    # Receipt path (approve_qonto_expense_attachment/2)
    txn1 = create_bank_txn!(context, "-33.00", "EUR", "expense")
    %{bank_transaction: posted1} = post_expense!(context, txn1)

    receipt = %{
      "document_type" => "receipt",
      "merchant_name" => "OVH",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 33.0
    }

    {task1, _upload1} = qonto_document_task!(context.tenant, receipt, posted1)
    {:ok, view1, html1} = live(context.conn, ~p"/inbox?id=#{task1.id}")
    assert html1 =~ "Attach to Expense"
    refute has_element?(view1, ~s(select[name="expense_account_id"]))

    {:ok, _unposted1} =
      BankTransactionMutationService.unpost(posted1, context.tenant,
        actor: context.actor,
        surface: :ui
      )

    submit_html1 =
      view1
      |> form("#doc-review-form", %{})
      |> render_submit()

    assert submit_html1 =~ "Failed to attach document"
    assert has_element?(view1, ~s(select[name="expense_account_id"]))
    assert submit_html1 =~ "Create Bill &amp; Match"

    # Invoice path (approve_and_report/5)
    txn2 = create_bank_txn!(context, "-44.00", "EUR", "expense")
    %{bank_transaction: posted2} = post_expense!(context, txn2)

    invoice = %{
      "document_type" => "invoice",
      "vendor_name" => "OVH",
      "customer_name" => "Conciergerie Dev",
      "invoice_number" => "F-UNPOST-44",
      "invoice_date" => "2026-12-01",
      "due_date" => "2026-12-31",
      "currency" => "EUR",
      "total_amount" => 44.0
    }

    {task2, _upload2} = qonto_document_task!(context.tenant, invoice, posted2)
    {:ok, view2, html2} = live(context.conn, ~p"/inbox?id=#{task2.id}")
    assert html2 =~ "Attach to Expense"
    refute has_element?(view2, ~s(select[name="expense_account_id"]))

    {:ok, _unposted2} =
      BankTransactionMutationService.unpost(posted2, context.tenant,
        actor: context.actor,
        surface: :ui
      )

    submit_html2 =
      view2
      |> form("#doc-review-form", %{})
      |> render_submit()

    assert submit_html2 =~ "Failed to create bill"
    assert has_element?(view2, ~s(select[name="expense_account_id"]))
    assert submit_html2 =~ "Create Bill &amp; Match"
  end

  # Helpers

  describe "links between documents and transactions" do
    test "a document without a transaction offers the exact amount, links it and approves it",
         context do
      txn = create_bank_txn!(context, "-35.00", "EUR", "expense")
      other = create_bank_txn!(context, "-36.00", "EUR", "expense")
      {task, upload} = document_task!(context.tenant, bakery_receipt())

      {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")
      assert html =~ "Possible transactions"
      refute has_element?(view, "#link-transaction-#{other.id}")

      view |> element("#link-transaction-#{txn.id}") |> render_click()
      assert has_element?(view, "#doc-review-qonto-banner")
      assert has_element?(view, "#unlink-transaction")

      view
      |> form("#doc-review-form", %{"expense_account_id" => context.expense_account.id})
      |> render_submit()

      matched =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert matched.transaction_type == "bill_payment"

      # The file did not come from Qonto: it must not be listed among those sent to Pennylane.
      assert QontoAttachments.get(context.tenant.id, upload.id) == nil
    end

    test "a link made by hand can be removed", context do
      txn = create_bank_txn!(context, "-35.00", "EUR", "expense")
      {task, _upload} = document_task!(context.tenant, bakery_receipt())
      {:ok, view, _html} = live(context.conn, ~p"/inbox?id=#{task.id}")

      view |> element("#link-transaction-#{txn.id}") |> render_click()
      view |> element("#unlink-transaction") |> render_click()

      refute has_element?(view, "#doc-review-qonto-banner")
      assert has_element?(view, "#link-transaction-#{txn.id}")
    end

    test "a Qonto document of another amount says so and offers nothing", context do
      txn = create_bank_txn!(context, "-99.00", "EUR", "expense")
      create_bank_txn!(context, "-35.00", "EUR", "expense")
      {task, _upload} = qonto_document_task!(context.tenant, bakery_receipt(), txn)

      {:ok, view, html} = live(context.conn, ~p"/inbox?id=#{task.id}")

      assert has_element?(view, "#doc-review-transaction-mismatch")
      refute has_element?(view, "#doc-review-transaction-candidates")
      refute has_element?(view, "#unlink-transaction")
      assert html =~ "Amount differs"
    end

    test "both inbox rows and both transaction panes show the link", context do
      txn = create_bank_txn!(context, "-35.00", "EUR", "expense")
      {task, _upload} = qonto_document_task!(context.tenant, bakery_receipt(), txn)

      {:ok, inbox, html} = live(context.conn, ~p"/inbox")
      assert html =~ "Transaction linked"
      assert html =~ "Document linked"

      inbox |> element("#inbox-table-row-#{txn.id}") |> render_click()
      assert has_element?(inbox, ~s(#linked-documents a[href="/inbox?id=#{task.id}"]))

      {:ok, bank, html} =
        live(context.conn, ~p"/banking/#{context.bank_account.id}/transactions/#{txn.id}")

      assert html =~ ~s(aria-label="Document linked")
      assert has_element?(bank, ~s(#linked-documents a[href="/inbox?id=#{task.id}"]))
    end
  end

  test "one answer categorizes every transaction of the same name, and only those", context do
    same = for _ <- 1..3, do: create_bank_txn!(context, "-35.00", "EUR", "expense")
    incoming = create_bank_txn!(context, "35.00", "EUR", "deposit")

    {:ok, view, html} = live(context.conn, ~p"/inbox?type=transactions")
    assert html =~ "3 transactions"
    assert has_element?(view, "button[phx-value-type=transactions]", "4")

    [row] = Enum.filter(same, &has_element?(view, "#inbox-table-row-#{&1.id}"))
    view |> element("#inbox-table-row-#{row.id}") |> render_click()
    assert has_element?(view, "#inbox-save-as-rule[checked]")

    # Without an account nothing is saved: an empty rule would take the name of the right one.
    view |> element("button[phx-click=post_transaction]") |> render_click()

    assert Banking.list_bank_transaction_rules!(tenant: context.tenant.id, authorize?: false) ==
             []

    view
    |> element("form[phx-change=categorize_form_change]")
    |> render_change(%{
      "transaction_type" => "expense",
      "expense_account_id" => context.expense_account.id,
      "save_as_rule" => "true"
    })

    view |> element("button[phx-click=post_transaction]") |> render_click()
    render(view)

    account = context.expense_account.id
    reload = &Banking.get_bank_transaction!(&1.id, tenant: context.tenant.id, authorize?: false)
    assert Enum.map(same, &reload.(&1).expense_account_id) == [account, account, account]
    assert reload.(incoming).expense_account_id == nil
  end

  defp bakery_receipt do
    %{
      "document_type" => "receipt",
      "merchant_name" => "Boulangerie",
      "receipt_date" => "2026-12-01",
      "currency" => "EUR",
      "receipt_total" => 35.0
    }
  end

  defp create_bank_txn!(context, amount, currency, type) do
    {:ok, txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-inbox-txn-#{System.unique_integer([:positive])}",
            "amount" => Decimal.new(amount),
            "currency" => currency,
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "OVH SAS",
            "merchant_name" => "OVH",
            "transaction_type" => type
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    txn
  end

  defp post_expense!(context, txn) do
    {:ok, result} =
      BankTransactionMutationService.categorize_and_post(
        txn,
        %{
          "transaction_type" => "expense",
          "expense_account_id" => context.expense_account.id
        },
        context.tenant,
        actor: context.actor,
        surface: :ui
      )

    result
  end

  defp qonto_document_task!(tenant, extracted, txn) do
    {task, upload} = document_task!(tenant, extracted)

    meta =
      Map.put(upload.meta || %{}, "qonto", %{
        "attachment_ids" => ["qonto-att-#{System.unique_integer([:positive])}"],
        "bank_transaction_id" => txn.id,
        "settled_on" => "2026-12-01",
        "linked_at" => "2026-12-01T10:00:00Z"
      })

    Repo.with_tenant(tenant.id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant.id and u.id == ^upload.id)
      |> Repo.update_all(set: [meta: meta])
    end)

    {task, %{upload | meta: meta}}
  end

  defp account_by_slot!(tenant, slot) do
    Account
    |> Ash.Query.for_read(:by_slot, %{slot: slot})
    |> Ash.read_one!(tenant: tenant.id)
  end

  defp attachments(tenant_id, record_id) do
    TenantRecords.all(
      tenant_id,
      from(row in Attachment, where: row.tenant_id == ^tenant_id and row.record_id == ^record_id)
    )
  end

  defp count_records(tenant_id, resource) do
    TenantRecords.all(tenant_id, from(row in resource, where: row.tenant_id == ^tenant_id))
    |> length()
  end
end
