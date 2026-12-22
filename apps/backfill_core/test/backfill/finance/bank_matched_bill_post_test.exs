# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.BankMatchedBillPostTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.DocumentReviewFixtures
  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Dashboard.DashboardData
  alias Backfill.Domains.{Banking, Ledger, Procurement}

  alias Backfill.Finance.{
    BankTransactionMutationService,
    BankTransactionPostingService,
    VendorBillAutoPost
  }

  alias Backfill.Inbound.Finance.VendorBillWorkflow
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Matching.BillMatcher
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, BillPayment, VendorBill}
  alias Backfill.Resources.Upload
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  @ui_request %{request_id: "post-test-req", session_digest: String.duplicate("d", 64)}

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        with_default_chart: true,
        name: "Conciergerie Dev",
        functional_currency: "EUR"
      })

    _conn = ConnectionDefaults.ensure_api_connection_id!(tenant)
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, tenant_user)

    bank_gl = account_by_slot!(tenant, "cash")
    expense_account = account_by_slot!(tenant, "expense")

    {:ok, bank_account} =
      Banking.ingest_bank_account(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-acc-post-1",
            "institution_name" => "Qonto",
            "name" => "Compte Pro",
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

  test "suggestion_complete? is true for matched bill_payment and false for unmatched bill_payment",
       context do
    {txn, _bill} = create_matched_pending!(context, "60.00")

    assert BankTransactionPostingService.suggestion_complete?(txn)

    assert {:ok, %{transaction_type: "bill_payment", matched_vendor_bill_id: _}} =
             BankTransactionPostingService.suggested_categorize_params(txn)

    unmatched = %{txn | metadata: %{}}
    refute BankTransactionPostingService.suggestion_complete?(unmatched)
    assert :incomplete == BankTransactionPostingService.suggested_categorize_params(unmatched)
  end

  test "BankTransactionMutationService.post/3 auto-posts draft VendorBill (with VAT 44566) and settles it",
       context do
    set_vat(context.tenant.id, %{"deduction" => "full"})
    {txn, bill} = create_matched_pending!(context, "120.00", with_vat?: true)
    assert bill.approval_status == :draft

    assert {:ok, %{bank_transaction: posted, linked_document: %BillPayment{}}} =
             BankTransactionMutationService.post(txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert posted.status == :posted
    assert posted.transaction_type == "bill_payment"

    updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert updated_bill.approval_status == :approved
    assert updated_bill.payment_status == :paid
    assert %Account{code: "44566"} = account_by_slot!(context.tenant, "tax_recoverable")
  end

  test "BankTransactionMutationService.post/3 blocks cleanly without orphan BillPayment when VAT unset, approval required, or bill void",
       context do
    # VAT unset
    {txn_vat, bill_vat} = create_matched_pending!(context, "120.00", with_vat?: true)

    assert {:error, :vat_deduction_unset} =
             BankTransactionMutationService.post(txn_vat, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill_vat.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert Banking.get_bank_transaction!(txn_vat.id, tenant: context.tenant.id, authorize?: false).status ==
             :pending

    # Approval required
    set_vat(context.tenant.id, %{"deduction" => "full"})
    set_approval_settings(context.tenant.id, %{"vendor_bill" => true})

    assert {:error, :vendor_bill_approval_required} =
             BankTransactionMutationService.post(txn_vat, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill_vat.id, tenant: context.tenant.id).approval_status ==
             :draft

    # Void bill
    set_approval_settings(context.tenant.id, %{})

    {:ok, _voided} =
      VendorBillWorkflow.process(
        context.tenant,
        bill_vat,
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :void,
          target_document_id: bill_vat.id,
          idempotency_key: "void-#{bill_vat.id}",
          idempotency_scope: "vendor_bill:ui:lifecycle",
          executor_id: "test/void"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    assert {:error, :vendor_bill_void} =
             BankTransactionMutationService.post(txn_vat, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert count_records(context.tenant.id, BillPayment) == 0
  end

  test "BankTransactionMutationService.post_batch/3 posts a mixed batch of expense and matched bill_payment",
       context do
    {bill_txn, bill} = create_matched_pending!(context, "75.00")

    {:ok, exp_txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-exp-batch-1",
            "amount" => Decimal.new("-15.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-02 10:00:00Z],
            "description" => "Coffee",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    {:ok, exp_txn} =
      Banking.categorize_bank_transaction(
        exp_txn,
        %{transaction_type: "expense", expense_account_id: context.expense_account.id},
        tenant: context.tenant.id,
        actor: context.actor
      )

    assert {:ok, results} =
             BankTransactionMutationService.post_batch([exp_txn, bill_txn], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert length(results) == 2
    assert Enum.all?(results, &(&1.bank_transaction.status == :posted))

    updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert updated_bill.approval_status == :approved
    assert updated_bill.payment_status == :paid
  end

  test "BankTransactionPostingService.categorize_and_post/4 posts a matched bill_payment",
       context do
    {txn, bill} = create_matched_pending!(context, "42.00")
    {:ok, params} = BankTransactionPostingService.suggested_categorize_params(txn)

    assert {:ok, posted} =
             BankTransactionPostingService.categorize_and_post(txn, params, context.tenant,
               actor: context.actor
             )

    assert posted.status == :posted

    updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert updated_bill.approval_status == :approved
    assert updated_bill.payment_status == :paid
  end

  test "BillMatcher.suggest_matches/3 includes linked draft VendorBill for matched bill_payment",
       context do
    {txn, bill} = create_matched_pending!(context, "88.00")

    assert {:ok, [first | _]} = BillMatcher.suggest_matches(txn, context.tenant)
    assert first.document_type == :vendor_bill
    assert first.document.id == bill.id
    assert first.match_key == "vendor_bill:#{bill.id}"
    assert first.confidence == 1.0
  end

  test "post_batch/3 with a mixed batch containing an invalid transaction does not auto-post any draft bill",
       context do
    {txn_bill, bill} = create_matched_pending!(context, "75.00")
    assert bill.approval_status == :draft

    {:ok, uncategorized_txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-uncat-#{System.unique_integer([:positive])}",
            "amount" => Decimal.new("-15.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Missing transfer account",
            "transaction_type" => "transfer_out"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:error, {failed_id, _reason}} =
             BankTransactionMutationService.post_batch(
               [txn_bill, uncategorized_txn],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == uncategorized_txn.id
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert Banking.get_bank_transaction!(txn_bill.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status ==
             :pending
  end

  test "BankTransactionMutationService.post/3 is idempotent on retry for an already posted matched bill_payment",
       context do
    {txn, bill} = create_matched_pending!(context, "64.00")
    key = "matched-bill-post-retry-#{txn.id}"

    assert {:ok, %{bank_transaction: posted, linked_document: %BillPayment{id: payment_id}}} =
             BankTransactionMutationService.post(txn, context.tenant,
               actor: context.actor,
               surface: :ui,
               idempotency_key: key
             )

    assert posted.status == :posted

    assert {:ok, %{bank_transaction: retried, linked_document: %BillPayment{id: ^payment_id}}} =
             BankTransactionMutationService.post(posted, context.tenant,
               actor: context.actor,
               surface: :ui,
               idempotency_key: key
             )

    assert retried.id == posted.id
    assert count_records(context.tenant.id, BillPayment) == 1
    assert count_records(context.tenant.id, VendorBill) == 1

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).payment_status ==
             :paid
  end

  test "post_batch/3 fails before auto-posting draft bill when transaction vendor_id mismatches bill vendor",
       context do
    {txn, bill} = create_matched_pending!(context, "65.00")
    other_vendor = create_vendor!(context, "Other Vendor", "other-vendor-65")

    {:ok, mismatched_txn} =
      Banking.categorize_bank_transaction(
        txn,
        %{vendor_id: other_vendor.id},
        tenant: context.tenant.id,
        actor: context.actor
      )

    assert {:error, {failed_id, :bank_transaction_vendor_mismatch}} =
             BankTransactionMutationService.post_batch([mismatched_txn], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == mismatched_txn.id
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "post/3 and post_batch/3 succeed when VendorBill.vendor_id is a non-UUID source_id matching BankTransaction.vendor_id UUID",
       context do
    vendor = create_vendor!(context, "External Vendor", "ext-vendor-88")

    {:ok, txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-ext-vendor-88",
            "amount" => Decimal.new("-88.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "External Vendor",
            "merchant_name" => "External Vendor",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    {:ok, %{document_id: bill_id}} =
      VendorBillWorkflow.process(
        context.tenant,
        %{
          "source_system" => "ui",
          "source_id" => "ext-bill-88",
          "connection_id" => ConnectionDefaults.ensure_api_connection_id!(context.tenant),
          "vendor_id" => vendor.source_id,
          "vendor_name" => vendor.name,
          "currency" => "EUR",
          "bill_date" => "2026-12-01",
          "due_date" => "2026-12-31",
          "total_amount" => "88.00",
          "subtotal" => "88.00",
          "tax_amount" => "0.00",
          "approval_status" => "draft",
          "lines" => [
            %{
              "line_key" => "l1",
              "description" => "External service",
              "amount" => "88.00",
              "account_id" => context.expense_account.id
            }
          ]
        },
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :create,
          idempotency_key: "create-ext-bill-88",
          idempotency_scope: "vendor_bill:ui:create",
          executor_id: "test/create"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
    assert bill.vendor_id == vendor.source_id

    assert :ok =
             Repo.with_tenant(context.tenant.id, fn ->
               QontoMatch.link_pending_bank_transaction(
                 context.tenant.id,
                 txn,
                 bill.id,
                 context.actor
               )
             end)

    txn_with_uuid =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert txn_with_uuid.vendor_id == vendor.id

    assert {:ok, [%{bank_transaction: posted, linked_document: %BillPayment{}}]} =
             BankTransactionMutationService.post_batch([txn_with_uuid], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert posted.status == :posted
    assert posted.vendor_id == vendor.id

    # Also verify single post/3 with a second non-UUID vendor source_id bill and colliding source_id in another system
    _other_system_vendor = create_vendor!(context, "Colliding Vendor", "ext-vendor-88", "xero")

    {:ok, txn2} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-ext-vendor-88-single",
            "amount" => Decimal.new("-44.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "External Vendor 2",
            "merchant_name" => "External Vendor",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    {:ok, %{document_id: bill2_id}} =
      VendorBillWorkflow.process(
        context.tenant,
        %{
          "source_system" => "ui",
          "source_id" => "ext-bill-88-single",
          "connection_id" => ConnectionDefaults.ensure_api_connection_id!(context.tenant),
          "vendor_id" => vendor.source_id,
          "vendor_name" => vendor.name,
          "currency" => "EUR",
          "bill_date" => "2026-12-01",
          "due_date" => "2026-12-31",
          "total_amount" => "44.00",
          "subtotal" => "44.00",
          "tax_amount" => "0.00",
          "approval_status" => "draft",
          "lines" => [
            %{
              "line_key" => "l1",
              "description" => "External service 2",
              "amount" => "44.00",
              "account_id" => context.expense_account.id
            }
          ]
        },
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :create,
          idempotency_key: "create-ext-bill-88-single",
          idempotency_scope: "vendor_bill:ui:create",
          executor_id: "test/create"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    assert :ok =
             Repo.with_tenant(context.tenant.id, fn ->
               QontoMatch.link_pending_bank_transaction(
                 context.tenant.id,
                 txn2,
                 bill2_id,
                 context.actor
               )
             end)

    txn2_linked =
      Banking.get_bank_transaction!(txn2.id, tenant: context.tenant.id, authorize?: false)

    assert txn2_linked.vendor_id == vendor.id

    assert {:ok, %{bank_transaction: posted2, linked_document: %BillPayment{}}} =
             BankTransactionMutationService.post(txn2_linked, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert posted2.status == :posted
    assert posted2.vendor_id == vendor.id
  end

  test "BillMatcher.suggest_matches/3 returns matched bill even when merchant/description contains transfer (e.g. WeTransfer)",
       context do
    {txn, bill} = create_matched_pending!(context, "42.00")

    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!(
        "UPDATE finance_bank_transactions SET description = 'WeTransfer BV', merchant_name = 'WeTransfer' WHERE id = $1",
        [Ecto.UUID.dump!(txn.id)]
      )
    end)

    wetransfer_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert BillMatcher.match_candidate?(wetransfer_txn)
    assert {:ok, [top | _]} = BillMatcher.suggest_matches(wetransfer_txn, context.tenant)
    assert top.document_type == :vendor_bill
    assert top.document.id == bill.id
    assert top.confidence == 1.0
  end

  test "VendorBillAutoPost does not require tax_recoverable for exempt VAT allocation or default expense slot when lines have explicit accounts",
       context do
    set_vat(context.tenant.id, %{"deduction" => "partial", "coefficient" => "60"})

    {txn, bill} =
      create_matched_pending!(context, "120.00", with_vat?: true, vat_allocation: "exempt")

    Repo.with_tenant(context.tenant.id, fn ->
      # Remove default expense slot while lines carry an explicit account_id
      Repo.query!(
        "UPDATE finance_accounts SET slot = NULL WHERE tenant_id = $1 AND slot = 'expense'",
        [Ecto.UUID.dump!(context.tenant.id)]
      )
    end)

    exempt_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)

    assert :ok =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               exempt_bill,
               txn,
               Decimal.new("120.00"),
               actor: context.actor
             )

    assert {:ok, posted} =
             BankTransactionMutationService.post(txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert posted.bank_transaction.status == :posted

    final_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert final_bill.approval_status == :approved
    assert final_bill.payment_status == :paid

    # 44566 must not have been created because exempt allocation has 0% deductible VAT
    assert is_nil(
             Account
             |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
             |> Ash.read_one!(tenant: context.tenant.id)
           )
  end

  test "DashboardData hides matched bill badge when transaction_type is no longer bill_payment",
       context do
    {txn, _bill} = create_matched_pending!(context, "53.00")

    [row_matched] = DashboardData.pending_bank_transactions(context.tenant.id, 10)
    assert row_matched.id == txn.id
    assert row_matched.suggested_account_name == "Supplier bill"

    {:ok, _changed} =
      Banking.categorize_bank_transaction(
        txn,
        %{transaction_type: "expense"},
        tenant: context.tenant.id,
        actor: context.actor
      )

    [row_expense] = DashboardData.pending_bank_transactions(context.tenant.id, 10)
    assert row_expense.id == txn.id
    assert is_nil(row_expense.suggested_account_name)
  end

  test "post/3 refuses cleanly without auto-posting draft bill when transaction posted_at is in a closed period",
       context do
    {txn, bill} = create_matched_pending!(context, "62.00")

    Repo.query!(
      "UPDATE tenants SET books_closed_through = $1, closing_date_enforcement = 'hard_block' WHERE id = $2",
      [~D[2026-12-01], Ecto.UUID.dump!(context.tenant.id)]
    )

    assert {:error, {:period_closed, ~D[2026-12-01]}} =
             BankTransactionMutationService.post(txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "VendorBillAutoPost.preflight_bank_settlement rejects partial, zero, and positive inflow amounts before ensure_posted",
       context do
    {txn, bill} = create_matched_pending!(context, "80.00")

    assert {:error, :bank_transaction_application_amount_mismatch} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               bill,
               txn,
               Decimal.new("40.00"),
               actor: context.actor
             )

    assert {:error, :bank_transaction_application_amount_invalid} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               bill,
               txn,
               Decimal.new("0.00"),
               actor: context.actor
             )

    {:ok, inflow_txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-inflow-preflight-test",
            "amount" => Decimal.new("80.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Inflow",
            "transaction_type" => "deposit"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:error, :bank_transaction_direction_invalid} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               bill,
               inflow_txn,
               Decimal.new("80.00"),
               actor: context.actor
             )
  end

  test "rejected post_batch/3 preflight does not prematurely provision account 44566", context do
    set_vat(context.tenant.id, %{"deduction" => "full"})
    {txn_vat, bill_vat} = create_matched_pending!(context, "120.00", with_vat?: true)

    {:ok, invalid_txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-invalid-44566-test",
            "amount" => Decimal.new("-10.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Missing transfer",
            "transaction_type" => "transfer_out"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:error, {_id, _reason}} =
             BankTransactionMutationService.post_batch([txn_vat, invalid_txn], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert Procurement.get_canonical_vendor_bill!(bill_vat.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert is_nil(
             Account
             |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
             |> Ash.read_one!(tenant: context.tenant.id)
           )
  end

  test "post_batch/3 rejects 44566 conflict during preflight without auto-posting earlier bills in the batch",
       context do
    set_vat(context.tenant.id, %{"deduction" => "full"})

    {:ok, _conflicting} =
      Ledger.create_canonical_account(
        %{
          tenant_id: context.tenant.id,
          source_system: "manual",
          source_id: "conflict-44566",
          code: "44566",
          name: "Custom 44566 Conflict Account",
          type: "asset",
          sub_type: "other_current_asset",
          active: true
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    {txn_plain, bill_plain} = create_matched_pending!(context, "50.00")
    {txn_vat, bill_vat} = create_matched_pending!(context, "120.00", with_vat?: true)

    assert {:error, {failed_id, {:missing_posting_slots, ["tax_recoverable"]}}} =
             BankTransactionMutationService.post_batch([txn_plain, txn_vat], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == txn_vat.id
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill_plain.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert Procurement.get_canonical_vendor_bill!(bill_vat.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "post_batch/3 refuses mixed batch with closed-period or non-pending standard item without auto-posting draft bill",
       context do
    {txn_matched, bill_draft} = create_matched_pending!(context, "75.00")

    {:ok, txn_closed_std} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-std-closed-batch",
            "amount" => Decimal.new("-30.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-11-15 12:00:00Z],
            "description" => "Closed period expense",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    {:ok, txn_closed_std} =
      Banking.categorize_bank_transaction(
        txn_closed_std,
        %{transaction_type: "expense", expense_account_id: context.expense_account.id},
        tenant: context.tenant.id,
        actor: context.actor
      )

    Repo.query!(
      "UPDATE tenants SET books_closed_through = $1, closing_date_enforcement = 'hard_block' WHERE id = $2",
      [~D[2026-11-30], Ecto.UUID.dump!(context.tenant.id)]
    )

    assert {:error, {failed_id, {:period_closed, ~D[2026-11-15]}}} =
             BankTransactionMutationService.post_batch(
               [txn_matched, txn_closed_std],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == txn_closed_std.id
    assert count_records(context.tenant.id, BillPayment) == 0

    assert Procurement.get_canonical_vendor_bill!(bill_draft.id, tenant: context.tenant.id).approval_status ==
             :draft

    # Open books back up, post a standard transaction, then include it in a mixed batch
    Repo.query!("UPDATE tenants SET books_closed_through = NULL WHERE id = $1", [
      Ecto.UUID.dump!(context.tenant.id)
    ])

    {:ok, %{bank_transaction: already_posted_std}} =
      BankTransactionMutationService.post(txn_closed_std, context.tenant,
        actor: context.actor,
        surface: :ui
      )

    assert {:error, {failed_non_pending_id, :bank_transaction_not_pending}} =
             BankTransactionMutationService.post_batch(
               [txn_matched, already_posted_std],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_non_pending_id == already_posted_std.id

    assert Procurement.get_canonical_vendor_bill!(bill_draft.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "post_batch/3 idempotent retry succeeds on already-posted batch containing a matched vendor bill",
       context do
    {txn_matched, bill} = create_matched_pending!(context, "92.00")

    {:ok, txn_std} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-std-retry-batch",
            "amount" => Decimal.new("-18.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Standard expense in retry batch",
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

    opts = [actor: context.actor, surface: :ui, idempotency_key: "batch-matched-retry-1"]

    assert {:ok, first_results} =
             BankTransactionMutationService.post_batch(
               [txn_matched, txn_std],
               context.tenant,
               opts
             )

    posted_txns = Enum.map(first_results, & &1.bank_transaction)
    assert Enum.all?(posted_txns, &(&1.status == :posted))

    # Retry with reloaded :posted transactions must replay accepted_retry cleanly
    assert {:ok, retry_results} =
             BankTransactionMutationService.post_batch(posted_txns, context.tenant, opts)

    assert Enum.map(retry_results, & &1.mutation_id) ==
             Enum.map(first_results, & &1.mutation_id)

    # Retry with initial stale :pending structs must also replay accepted_retry cleanly
    assert {:ok, stale_retry_results} =
             BankTransactionMutationService.post_batch(
               [txn_matched, txn_std],
               context.tenant,
               opts
             )

    assert Enum.map(stale_retry_results, & &1.mutation_id) ==
             Enum.map(first_results, & &1.mutation_id)

    assert count_records(context.tenant.id, BillPayment) == 1

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).payment_status ==
             :paid
  end

  test "post_batch/3 rejects two pending transactions targeting the same already-approved bill up front",
       context do
    {txn1, bill} = create_matched_pending!(context, "64.00")

    {:ok, _approved} =
      VendorBillAutoPost.ensure_posted(bill, context.tenant,
        actor: context.actor,
        surface: :ui
      )

    {:ok, txn2} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-dup-approved-bill",
            "amount" => Decimal.new("-64.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Duplicate approved bill match",
            "transaction_type" => "bill_payment"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    :ok =
      QontoMatch.link_pending_bank_transaction(context.tenant.id, txn2, bill.id, context.actor)

    txn2 =
      Banking.get_bank_transaction!(txn2.id, tenant: context.tenant.id, authorize?: false)

    assert {:error, {failed_id, :duplicate_matched_vendor_bill}} =
             BankTransactionMutationService.post_batch([txn1, txn2], context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == txn2.id
    assert count_records(context.tenant.id, BillPayment) == 0
  end

  test "post/3 idempotent retry succeeds when caller replays the initial :pending struct (with or without idempotency_key) and rejects mismatched retries",
       context do
    {txn_pending, bill} = create_matched_pending!(context, "71.00")

    opts = [actor: context.actor, surface: :ui, idempotency_key: "post-matched-stale-retry-1"]

    assert {:ok, first} =
             BankTransactionMutationService.post(txn_pending, context.tenant, opts)

    assert first.bank_transaction.status == :posted

    # Replay with the original stale :pending struct and same idempotency_key
    assert {:ok, retry} =
             BankTransactionMutationService.post(txn_pending, context.tenant, opts)

    assert retry.mutation_id == first.mutation_id
    assert retry.bank_transaction.status == :posted
    assert count_records(context.tenant.id, BillPayment) == 1

    # Replay with a different idempotency_key must fail without touching the bill
    assert {:error, :bank_transaction_not_pending} =
             BankTransactionMutationService.post(
               txn_pending,
               context.tenant,
               Keyword.put(opts, :idempotency_key, "post-matched-different-key")
             )

    # Replay with same idempotency_key but altered vendor_id must fail authority check
    assert {:error, :bank_transaction_retry_authority_mismatch} =
             BankTransactionMutationService.post(
               txn_pending,
               context.tenant,
               Keyword.put(opts, :categorization, %{"vendor_id" => Ecto.UUID.generate()})
             )

    # After unpost, replaying the original idempotency_key must fail authority check
    assert {:ok, _unposted} =
             BankTransactionMutationService.unpost(first.bank_transaction, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert {:error, :bank_transaction_retry_authority_mismatch} =
             BankTransactionMutationService.post(txn_pending, context.tenant, opts)

    # Replay without explicit idempotency_key (e.g. handle_quick_post double click)
    {txn_no_key, bill_no_key} = create_matched_pending!(context, "47.00")
    no_key_opts = [actor: context.actor, surface: :ui]

    assert {:ok, first_no_key} =
             BankTransactionMutationService.post(txn_no_key, context.tenant, no_key_opts)

    assert {:ok, retry_no_key} =
             BankTransactionMutationService.post(txn_no_key, context.tenant, no_key_opts)

    assert retry_no_key.mutation_id == first_no_key.mutation_id

    assert Procurement.get_canonical_vendor_bill!(bill_no_key.id, tenant: context.tenant.id).payment_status ==
             :paid

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :approved
  end

  test "VendorBillAutoPost.preflight_bank_settlement and post/3 reject stale pending BankTransaction and VendorBill without orphan posting",
       context do
    {stale_txn, stale_bill} = create_matched_pending!(context, "88.00")

    # Exclude the transaction in DB while keeping stale_txn (:pending) in memory
    {:ok, _excluded} =
      Banking.exclude_bank_transaction(stale_txn, tenant: context.tenant.id, actor: context.actor)

    assert {:error, :bank_transaction_not_pending} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               stale_bill,
               stale_txn,
               Decimal.new("88.00"),
               actor: context.actor
             )

    # Modify the transaction in DB while keeping it :pending (recategorized to expense)
    {stale_pending_txn, draft_bill_preserved} = create_matched_pending!(context, "61.00")

    {:ok, _recategorized} =
      Banking.categorize_bank_transaction(
        stale_pending_txn,
        %{transaction_type: "expense", expense_account_id: context.expense_account.id},
        tenant: context.tenant.id,
        actor: context.actor
      )

    assert {:error, :bank_transaction_dependency_changed} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               draft_bill_preserved,
               stale_pending_txn,
               Decimal.new("61.00"),
               actor: context.actor
             )

    assert {:error, :bank_transaction_dependency_changed} =
             BankTransactionMutationService.post(stale_pending_txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert Procurement.get_canonical_vendor_bill!(draft_bill_preserved.id,
             tenant: context.tenant.id
           ).approval_status == :draft

    # Also verify stale VendorBill: void the bill in DB while keeping stale_bill2 (:draft) in memory
    {fresh_txn2, stale_bill2} = create_matched_pending!(context, "93.00")

    {:ok, _voided} =
      VendorBillWorkflow.process(
        context.tenant,
        stale_bill2,
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :void,
          target_document_id: stale_bill2.id,
          idempotency_key: "void-#{stale_bill2.id}",
          idempotency_scope: "vendor_bill:ui:lifecycle",
          executor_id: "test/void"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    assert {:error, :vendor_bill_void} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               stale_bill2,
               fresh_txn2,
               Decimal.new("93.00"),
               actor: context.actor
             )
  end

  test "post_batch/3 rejects mixed batch up front when a matched bill is void or already paid without posting earlier standard transactions",
       context do
    {:ok, txn_std} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-std-before-void-bill",
            "amount" => Decimal.new("-25.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Standard expense before void bill",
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

    # 1) Void bill (not draft/pending_approval)
    {txn_void_bill, bill_to_void} = create_matched_pending!(context, "55.00")

    {:ok, _voided} =
      VendorBillWorkflow.process(
        context.tenant,
        bill_to_void,
        actor: context.actor,
        actor_provenance: [
          surface: :ui,
          action: :void,
          target_document_id: bill_to_void.id,
          idempotency_key: "void-batch-#{bill_to_void.id}",
          idempotency_scope: "vendor_bill:ui:lifecycle",
          executor_id: "test/void"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    assert {:error, {failed_void_id, :vendor_bill_void}} =
             BankTransactionMutationService.post_batch(
               [txn_std, txn_void_bill],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_void_id == txn_void_bill.id

    assert Banking.get_bank_transaction!(txn_std.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :pending

    assert count_records(context.tenant.id, BillPayment) == 0

    # 2) Already-paid bill (linked while unpaid, then paid via another transaction)
    {txn_paid_first, bill_paid} = create_matched_pending!(context, "67.00")

    {:ok, txn_second_for_paid} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-second-paid-bill",
            "amount" => Decimal.new("-67.00"),
            "currency" => "EUR",
            "posted_at" => ~U[2026-12-01 12:00:00Z],
            "description" => "Second txn pointing to paid bill",
            "transaction_type" => "expense"
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    :ok =
      QontoMatch.link_pending_bank_transaction(
        context.tenant.id,
        txn_second_for_paid,
        bill_paid.id,
        context.actor
      )

    txn_second_for_paid =
      Banking.get_bank_transaction!(txn_second_for_paid.id,
        tenant: context.tenant.id,
        authorize?: false
      )

    assert txn_second_for_paid.metadata["matched_vendor_bill_id"] == bill_paid.id

    assert {:ok, _paid} =
             BankTransactionMutationService.post(txn_paid_first, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert {:error, {failed_paid_id, :vendor_bill_already_paid}} =
             BankTransactionMutationService.post_batch(
               [txn_std, txn_second_for_paid],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_paid_id == txn_second_for_paid.id

    assert Banking.get_bank_transaction!(txn_std.id,
             tenant: context.tenant.id,
             authorize?: false
           ).status == :pending
  end

  test "post_batch/3 rejects batch mixing a draft matched bill with an already-posted matched transaction without auto-posting the draft",
       context do
    {txn_draft, bill_draft} = create_matched_pending!(context, "48.00")
    {txn_posted_raw, _bill_posted} = create_matched_pending!(context, "52.00")

    {:ok, %{bank_transaction: txn_already_posted}} =
      BankTransactionMutationService.post(txn_posted_raw, context.tenant,
        actor: context.actor,
        surface: :ui
      )

    assert {:error, {failed_id, :bank_transaction_not_pending}} =
             BankTransactionMutationService.post_batch(
               [txn_draft, txn_already_posted],
               context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert failed_id == txn_already_posted.id

    assert Procurement.get_canonical_vendor_bill!(bill_draft.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  test "VendorBillAutoPost.ensure_posted/3 and preflight_bank_settlement/5 reject :viewer and cross-tenant actors without provisioning 44566",
       context do
    set_vat(context.tenant.id, %{"deduction" => "full"})
    {txn_vat, bill_vat} = create_matched_pending!(context, "120.00", with_vat?: true)

    {viewer_user, _t, viewer_tu} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant, role: :viewer})

    viewer_actor = Actor.new(viewer_user, context.tenant, viewer_tu)

    other_tenant =
      TenantsFixtures.tenant_fixture(%{with_default_chart: false, name: "Other Tenant"})

    {other_user, _ot, other_tu} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: other_tenant, role: :admin})

    other_actor = Actor.new(other_user, other_tenant, other_tu)

    write_only_api_actor =
      Actor.for_api_client(context.tenant,
        scopes: ["finance:write"],
        api_client_id: Ecto.UUID.generate(),
        api_client_name: "Write Only Client"
      )

    cross_tenant_sysadmin = %{other_actor | is_system_admin: true}

    unidentified_api_actor =
      Actor.for_api_client(context.tenant, scopes: ["finance:read", "finance:write"])

    for unauthorized <- [
          viewer_actor,
          other_actor,
          cross_tenant_sysadmin,
          write_only_api_actor,
          unidentified_api_actor,
          Actor.system(),
          nil
        ] do
      assert {:error, :forbidden} =
               VendorBillAutoPost.preflight_bank_settlement(
                 context.tenant,
                 bill_vat,
                 txn_vat,
                 Decimal.new("120.00"),
                 actor: unauthorized
               )

      assert {:error, :forbidden} =
               VendorBillAutoPost.ensure_posted(bill_vat, context.tenant,
                 actor: unauthorized,
                 surface: :ui
               )
    end

    assert {:error, :forbidden} =
             BankTransactionMutationService.post(txn_vat, context.tenant,
               actor: viewer_actor,
               surface: :ui
             )

    assert Procurement.get_canonical_vendor_bill!(bill_vat.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert is_nil(
             Account
             |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
             |> Ash.read_one!(tenant: context.tenant.id)
           )
  end

  test "VendorBillAutoPost.check_bank_account_ready/2 rejects inactive bank GL account before auto-post",
       context do
    {txn, bill} = create_matched_pending!(context, "77.00")

    Repo.query!(
      "UPDATE finance_accounts SET active = false WHERE id = $1",
      [Ecto.UUID.dump!(context.bank_account.gl_account_id)]
    )

    assert {:error, :bank_transaction_account_dependency_inactive} =
             VendorBillAutoPost.check_bank_account_ready(context.tenant.id, txn)

    assert {:error, :bank_transaction_account_dependency_inactive} =
             VendorBillAutoPost.preflight_bank_settlement(
               context.tenant,
               bill,
               txn,
               Decimal.new("77.00"),
               actor: context.actor
             )
  end

  test "VendorBillAutoPost.ensure_posted/3 recovers a :pending_approval bill with the same fixed idempotency_key after a partial :post failure",
       context do
    {_txn, bill} = create_matched_pending!(context, "63.00")
    fixed_key = "bank-txn-auto-post:recovery-test:#{bill.id}"

    # Force :submit to succeed and :approve to fail via PostingReadiness (missing "ap" slot),
    # simulating a partial :post group on "#{fixed_key}:post".
    ap_account =
      Account
      |> Ash.Query.for_read(:by_slot, %{slot: "ap"})
      |> Ash.read_one!(tenant: context.tenant.id)

    Repo.query!("UPDATE finance_accounts SET slot = NULL WHERE id = $1", [
      Ecto.UUID.dump!(ap_account.id)
    ])

    assert {:error, _failed_approve} =
             VendorBillWorkflow.process(
               context.tenant,
               bill,
               actor: context.actor,
               actor_provenance: [
                 surface: :ui,
                 action: :post,
                 target_document_id: bill.id,
                 idempotency_key: "#{fixed_key}:post",
                 idempotency_scope: "vendor_bill:ui:auto_post",
                 executor_id: "Backfill.Finance.VendorBillAutoPost/post"
               ],
               quarantine?: false,
               reactor_async?: false,
               workflow_tracking?: false
             )

    pending_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    assert pending_bill.approval_status == :pending_approval

    # Restore "ap" slot and retry ensure_posted/3 with the exact same caller idempotency_key
    Repo.query!("UPDATE finance_accounts SET slot = 'ap' WHERE id = $1", [
      Ecto.UUID.dump!(ap_account.id)
    ])

    assert {:ok, approved_bill} =
             VendorBillAutoPost.ensure_posted(pending_bill, context.tenant,
               actor: context.actor,
               surface: :ui,
               idempotency_key: fixed_key
             )

    assert approved_bill.approval_status == :approved
  end

  test "post/3 rejects matched draft bill whose vendor no longer exists without auto-posting it",
       context do
    {txn, bill} = create_matched_pending!(context, "65.00")
    missing_vendor_id = Ecto.UUID.generate()

    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!(
        "UPDATE finance_vendor_bills SET vendor_id = $1 WHERE id = $2",
        [missing_vendor_id, Ecto.UUID.dump!(bill.id)]
      )

      Repo.query!(
        "UPDATE finance_bank_transactions SET vendor_id = NULL WHERE id = $1",
        [Ecto.UUID.dump!(txn.id)]
      )
    end)

    stale_txn =
      Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

    assert {:error, :bill_payment_vendor_dependency_missing} =
             BankTransactionMutationService.post(stale_txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft

    assert count_records(context.tenant.id, BillPayment) == 0

    assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
             :pending

    message = VendorBillAutoPost.error_message(:bill_payment_vendor_dependency_missing)
    refute message =~ "Posting failed:"
    assert message =~ "vendor"

    # Ambiguous vendor source_id across source systems also rejects cleanly before ensure_posted.
    _v1 = create_vendor!(context, "Dup Vendor A", "dup-source-65", "xero")
    _v2 = create_vendor!(context, "Dup Vendor B", "dup-source-65", "quickbooks")

    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!(
        "UPDATE finance_vendor_bills SET vendor_id = $1 WHERE id = $2",
        ["dup-source-65", Ecto.UUID.dump!(bill.id)]
      )
    end)

    assert {:error, :bill_payment_vendor_dependency_ambiguous} =
             BankTransactionMutationService.post(stale_txn, context.tenant,
               actor: context.actor,
               surface: :ui
             )

    assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).approval_status ==
             :draft
  end

  # Helpers

  defp create_matched_pending!(context, amount_str, opts \\ []) do
    with_vat? = Keyword.get(opts, :with_vat?, false)
    vat_allocation = Keyword.get(opts, :vat_allocation)

    {:ok, txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-pending-#{System.unique_integer([:positive])}",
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
      "customer_name" => "Conciergerie Dev",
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
      |> then(fn p ->
        if vat_allocation,
          do: Map.put(p, "metadata", %{"vat_allocation" => vat_allocation}),
          else: p
      end)

    {:ok, %{document_id: bill_id}} =
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :vendor_bill,
        payload,
        context.actor,
        %{@ui_request | request_id: "req-#{System.unique_integer([:positive])}"}
      )

    txn = Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)
    bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
    {txn, bill}
  end

  defp create_vendor!(context, name, source_id, source_system \\ "ui") do
    {:ok, vendor} =
      Ledger.create_canonical_vendor(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => source_system,
            "source_id" => source_id,
            "connection_id" => ConnectionDefaults.ensure_api_connection_id!(context.tenant),
            "name" => name
          }
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    vendor
  end

  defp set_vat(tenant_id, settings) do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
  end

  defp set_approval_settings(tenant_id, settings) do
    Repo.query!("UPDATE tenants SET approval_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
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
