# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankAccountsLiveQontoPostTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.DocumentReviewFixtures
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Backfill.Actor
  alias Backfill.Domains.{Banking, Procurement}
  alias Backfill.Inbound.Finance.VendorBillWorkflow
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, BillPayment}
  alias Backfill.Resources.Upload
  alias Backfill.Test.TenantRecords

  setup [:register_and_log_in_user]

  setup %{tenant: tenant, user: user, tenant_user: tenant_user} do
    Repo.query!("UPDATE tenants SET functional_currency = 'EUR' WHERE id = $1", [
      Ecto.UUID.dump!(tenant.id)
    ])

    tenant = %{tenant | functional_currency: "EUR"}
    Backfill.TenantsFixtures.create_default_chart(tenant.id)
    _conn = ConnectionDefaults.ensure_api_connection_id!(tenant)
    actor = Actor.new(user, tenant, tenant_user)

    bank_gl = account_by_slot!(tenant, "cash")
    expense_account = account_by_slot!(tenant, "expense")

    {:ok, bank_account} =
      Banking.ingest_bank_account(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-ui-post-acc",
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
      tenant: tenant,
      actor: actor,
      bank_account: bank_account,
      expense_account: expense_account
    }
  end

  test "Banking detail pane pre-selects linked draft VendorBill and Save & Post auto-posts and pays it",
       context do
    {txn, bill} = create_matched_pending!(context, "95.00")

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    html =
      view
      |> element(~s(tr[phx-click="select_record"][phx-value-id="#{txn.id}"]))
      |> render_click()

    assert html =~ "bill-match-vendor_bill:#{bill.id}"
    assert html =~ "Draft"

    view
    |> element(~s(button[phx-click="post_transaction"][phx-value-id="#{txn.id}"]))
    |> render_click()

    updated_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert updated_txn.status == :posted
    assert updated_bill.approval_status == :approved
    assert updated_bill.payment_status == :paid
  end

  test "Banking detail Save & Post refuses cleanly with explicit message when VAT setting is unset",
       context do
    {txn, bill} = create_matched_pending!(context, "120.00", with_vat?: true)

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    view
    |> element(~s(tr[phx-click="select_record"][phx-value-id="#{txn.id}"]))
    |> render_click()

    html =
      view
      |> element(~s(button[phx-click="post_transaction"][phx-value-id="#{txn.id}"]))
      |> render_click()

    assert html =~ "deducts VAT"
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "Banking detail Save & Post refuses partial allocation without auto-posting the draft VendorBill",
       context do
    {txn, bill} = create_matched_pending!(context, "90.00")

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    view
    |> element(~s(tr[phx-click="select_record"][phx-value-id="#{txn.id}"]))
    |> render_click()

    render_blur(
      view,
      "update_bill_allocation",
      %{"match-key" => "vendor_bill:#{bill.id}", "value" => "45.00"}
    )

    html =
      view
      |> element(~s(button[phx-click="post_transaction"][phx-value-id="#{txn.id}"]))
      |> render_click()

    assert html =~ "full bank transaction amount"
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "Banking detail Save & Post refuses inactive bank GL account without auto-posting the draft VendorBill",
       context do
    {txn, bill} = create_matched_pending!(context, "83.00")

    Repo.query!(
      "UPDATE finance_accounts SET active = false WHERE id = $1",
      [Ecto.UUID.dump!(context.bank_account.gl_account_id)]
    )

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    view
    |> element(~s(tr[phx-click="select_record"][phx-value-id="#{txn.id}"]))
    |> render_click()

    html =
      view
      |> element(~s(button[phx-click="post_transaction"][phx-value-id="#{txn.id}"]))
      |> render_click()

    assert html =~ "linked bank GL account is inactive"
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
             :pending
  end

  test "Banking quick_post and bulk_post auto-post linked draft VendorBill and pay it", context do
    {txn1, bill1} = create_matched_pending!(context, "40.00")
    {txn2, bill2} = create_matched_pending!(context, "65.00")

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    # quick_post
    render_click(view, "quick_post", %{"id" => txn1.id})

    assert Banking.get_bank_transaction!(txn1.id, tenant: context.tenant.id, authorize?: false).status ==
             :posted

    assert Procurement.get_canonical_vendor_bill!(bill1.id, tenant: context.tenant.id).payment_status ==
             :paid

    # bulk_post
    render_click(view, "toggle_select", %{"id" => txn2.id})
    render_click(view, "bulk_post", %{})

    assert Banking.get_bank_transaction!(txn2.id, tenant: context.tenant.id, authorize?: false).status ==
             :posted

    assert Procurement.get_canonical_vendor_bill!(bill2.id, tenant: context.tenant.id).payment_status ==
             :paid
  end

  test "Dashboard To Approve shows Post button for matched bill_payment and posts it in one click",
       context do
    {txn, bill} = create_matched_pending!(context, "72.00")

    {:ok, view, _html} = live(context.conn, ~p"/dashboard")
    html = render_async(view, 5_000)

    assert html =~ ~s(phx-click="post_transaction")
    assert html =~ ~s(phx-value-id="#{txn.id}")

    view
    |> element(~s(button[phx-click="post_transaction"][phx-value-id="#{txn.id}"]))
    |> render_click()

    assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
             :posted

    updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert updated_bill.approval_status == :approved
    assert updated_bill.payment_status == :paid
  end

  test "Bulk Post shows human-readable error without posting other rows when a linked bill is void",
       context do
    {:ok, txn_std} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-live-std-before-void",
            "amount" => Decimal.new("-19.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Standard row alongside void bill",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    {:ok, txn_std} =
      Banking.categorize_bank_transaction(
        txn_std,
        %{transaction_type: "expense", expense_account_id: context.expense_account.id},
        tenant: context.tenant.id,
        actor: context.actor
      )

    {txn_void, bill} = create_matched_pending!(context, "58.00")

    {:ok, _voided} =
      VendorBillWorkflow.process(
        context.tenant,
        bill,
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :void,
          target_document_id: bill.id,
          idempotency_key: "void-live-#{bill.id}",
          idempotency_scope: "vendor_bill:ui:lifecycle",
          executor_id: "test/void"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    render_click(view, "toggle_select", %{"id" => txn_std.id})
    render_click(view, "toggle_select", %{"id" => txn_void.id})
    html = render_click(view, "bulk_post", %{})

    assert html =~ "linked supplier bill is void"
    refute html =~ "bank_transaction_batch_failed"

    assert Banking.get_bank_transaction!(txn_std.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :pending

    assert Banking.get_bank_transaction!(txn_void.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :pending
  end

  test "Bulk Post formats partial batch failure and reloads posted transactions", context do
    # Create two standard transactions; sort by ID (matching BulkOperations.handle_bulk_post)
    # so the first runs in an open period and the second fails mid-batch in a closed period.
    txns =
      for idx <- [1, 2] do
        {:ok, txn} =
          Banking.ingest_bank_transaction(
            %{
              tenant_id: context.tenant.id,
              bank_account_id: context.bank_account.id,
              canonical: %{
                "source_system" => "qonto",
                "source_id" => "qonto-live-partial-#{idx}",
                "amount" => Decimal.new("-15.00"),
                "currency" => "EUR",
                "posted_at" => ~U[2026-12-05 12:00:00Z],
                "description" => "Partial batch row #{idx}",
                "transaction_type" => "expense"
              }
            },
            tenant: context.tenant.id,
            authorize?: false
          )

        {:ok, txn} =
          Banking.categorize_bank_transaction(
            txn,
            %{transaction_type: "expense", expense_account_id: context.expense_account.id},
            tenant: context.tenant.id,
            actor: context.actor
          )

        txn
      end

    [first_txn, second_txn] = Enum.sort_by(txns, & &1.id)

    # Give the second transaction an invalid repost predecessor so item 1 posts and item 2 fails
    # mid-batch with {:bank_transaction_batch_failed, :bank_transaction_repost_predecessor_invalid, [item1]}.
    Repo.query!(
      "UPDATE finance_bank_transactions SET metadata = $1 WHERE id = $2",
      [%{"bank_unpost_attempt_id" => Ecto.UUID.generate()}, Ecto.UUID.dump!(second_txn.id)]
    )

    {:ok, view, _html} = live(context.conn, ~p"/banking/#{context.bank_account.id}")

    render_click(view, "toggle_select", %{"id" => first_txn.id})
    render_click(view, "toggle_select", %{"id" => second_txn.id})
    html = render_click(view, "bulk_post", %{})

    assert html =~ "Posted 1 transaction before stopping:"
    refute html =~ "bank_transaction_batch_failed"

    assert Banking.get_bank_transaction!(first_txn.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :posted

    assert Banking.get_bank_transaction!(second_txn.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :pending
  end

  # Helpers

  defp create_matched_pending!(context, amount_str, opts \\ []) do
    with_vat? = Keyword.get(opts, :with_vat?, false)

    {:ok, txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-live-#{System.unique_integer([:positive])}",
            "amount" => Decimal.negate(Decimal.new(amount_str)),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "OVH SAS",
            "merchant_name" => "OVH",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    extracted = %{
      "document_type" => "invoice",
      "vendor_name" => "OVH",
      "customer_name" => context.tenant.name,
      "invoice_number" => "F-2026-#{System.unique_integer([:positive])}",
      "invoice_date" => "2026-12-01",
      "due_date" => "2026-12-31",
      "currency" => "EUR",
      "total_amount" => String.to_float(amount_str)
    }

    {task, upload} = document_task!(context.tenant, extracted)

    meta =
      Map.put(upload.meta || %{}, "qonto", %{
        "attachment_ids" => ["qonto-att-#{System.unique_integer([:positive])}"],
        "bank_transaction_id" => txn.id,
        "settled_on" => "2026-12-01",
        "linked_at" => "2026-12-01T10:00:00Z"
      })

    Repo.with_tenant(context.tenant.id, fn ->
      Upload
      |> where([u], u.tenant_id == ^context.tenant.id and u.id == ^upload.id)
      |> Repo.update_all(set: [meta: meta])
    end)

    lines =
      if with_vat? do
        [
          %{
            "line_key" => "l1",
            "description" => "OVH",
            "amount" => "100.00",
            "account_id" => context.expense_account.id
          },
          %{
            "line_key" => "l2",
            "line_type" => "tax",
            "description" => "TVA 20%",
            "amount" => "20.00",
            "tax_rate" => "20",
            "taxable_amount" => "100.00",
            "tax_amount" => "20.00"
          }
        ]
      else
        [
          %{
            "line_key" => "l1",
            "description" => "OVH",
            "amount" => amount_str,
            "account_id" => context.expense_account.id
          }
        ]
      end

    payload =
      %{
        "vendor_name" => "OVH",
        "document_number" => extracted["invoice_number"],
        "currency" => "EUR",
        "total_amount" => amount_str,
        "bill_date" => "2026-12-01",
        "lines" => lines
      }
      |> then(fn p ->
        if with_vat?,
          do: Map.merge(p, %{"subtotal" => "100.00", "tax_amount" => "20.00"}),
          else: p
      end)

    {:ok, %{document_id: bill_id}} =
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :vendor_bill,
        payload,
        context.actor,
        %{
          request_id: "live-req-#{System.unique_integer([:positive])}",
          session_digest: String.duplicate("e", 64)
        }
      )

    txn = Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)
    bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
    {txn, bill}
  end

  defp account_by_slot!(tenant, slot) do
    Account
    |> Ash.Query.for_read(:by_slot, %{slot: slot})
    |> Ash.read_one!(tenant: tenant.id)
  end

  defp count_records(tenant_id, resource) do
    TenantRecords.all(tenant_id, from(row in resource, where: row.tenant_id == ^tenant_id))
    |> length()
  end
end
