# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApprovalQontoTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.ApiClientsFixtures
  import Backfill.DocumentReviewFixtures
  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Documents.{Approval, Status}
  alias Backfill.Domains.{Banking, Finance, Inbox, Ledger, Procurement}
  alias Backfill.Finance.{BankTransactionMutationService, VendorBillAutoPost}
  alias Backfill.Finance.QontoAutomation
  alias Backfill.Inbound.Finance.{ExpenseWorkflow, VendorBillWorkflow}
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Matching.RuleMatcher
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Repo
  alias Backfill.Resources.{Attachment, CanonicalVersion, DocumentEdge, Upload}

  alias Backfill.Resources.Finance.{
    Account,
    BillPayment,
    Expense,
    Invoice,
    JournalEntry,
    JournalEntryLine,
    VendorBill
  }

  alias Backfill.Tenants
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Vat.Accounts
  alias Backfill.Workers.RunPoliciesWorker

  @ui_request %{request_id: "qonto-ui-req-1", session_digest: String.duplicate("a", 64)}

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        with_default_chart: true,
        name: "Conciergerie Dev",
        functional_currency: "EUR"
      })

    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    ui_actor = Actor.new(user, tenant, tenant_user)
    client = api_client_fixture(%{tenant: tenant, scopes: ["documents:write"]})

    _api_connection_id = ConnectionDefaults.ensure_api_connection_id!(tenant)
    bank_gl = account_by_slot!(tenant, "cash")
    expense_account = account_by_slot!(tenant, "expense")

    {:ok, bank_account} =
      Banking.ingest_bank_account(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-acc-1",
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
      ui_actor: ui_actor,
      client: client,
      bank_account: bank_account,
      expense_account: expense_account,
      bank_gl: bank_gl
    }
  end

  describe "Task 1: QontoMatch and attachment to posted/reconciled Expense" do
    test "API approval attaches Qonto document without VAT to posted Expense and keeps Unpost working",
         context do
      txn = create_bank_txn!(context, "-24.00", "EUR", "expense")
      posted = post_expense!(context, txn)
      expense_id = posted.linked_document.id

      {task, upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 24.0}), txn)

      assert {:ok, %{record_type: "expense", record_id: ^expense_id, merged: true}} =
               api_approve(context, upload)

      assert count_records(context.tenant.id, VendorBill) == 0
      assert count_records(context.tenant.id, Expense) == 1

      expense = Finance.get_expense!(expense_id, tenant: context.tenant.id, authorize?: false)
      assert is_binary(expense.receipt_storage_path)

      assert [%Attachment{record_type: "expense", record_id: ^expense_id}] =
               attachments(context.tenant.id, expense_id)

      assert %{status: "approved", record_type: "expense", record_id: ^expense_id} =
               Status.for_upload(context.tenant, upload)

      # Idempotent retry returns same result without duplicating attachments
      assert {:ok, %{record_type: "expense", record_id: ^expense_id, merged: true}} =
               api_approve(context, upload, "retry-1")

      assert length(attachments(context.tenant.id, expense_id)) == 1

      # Unpost remains fully functional because ledger / canonical version was not touched
      fresh_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert {:ok, %{bank_transaction: unposted}} =
               BankTransactionMutationService.unpost(fresh_txn, context.tenant,
                 actor: context.ui_actor,
                 surface: :ui
               )

      assert unposted.status == :pending
      assert Inbox.get_task!(task.id, tenant: context.tenant.id).status == :resolved
    end

    test "UI approval attaches Qonto document with VAT to posted Expense when VAT deduction is none",
         context do
      set_vat(context.tenant.id, %{"deduction" => "none"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      posted = post_expense!(context, txn)
      expense_id = posted.linked_document.id

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {task, upload} = qonto_document_task!(context.tenant, extracted, txn)

      payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "120.00",
        "subtotal" => "100.00",
        "tax_amount" => "20.00",
        "bill_date" => "2026-12-01",
        "lines" => [
          %{"line_key" => "l1", "description" => "OVH", "amount" => "100.00"},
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
      }

      assert {:ok, %{document_id: ^expense_id, record_type: "expense"}} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 context.ui_actor,
                 @ui_request
               )

      assert count_records(context.tenant.id, VendorBill) == 0
      assert length(attachments(context.tenant.id, expense_id)) == 1
      assert Status.for_upload(context.tenant, upload).record_type == "expense"

      # UI retry is idempotent even without expense_account_id
      assert {:ok, %{document_id: ^expense_id}} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 context.ui_actor,
                 @ui_request
               )

      assert length(attachments(context.tenant.id, expense_id)) == 1
    end

    test "reconciled Expense with VAT and unset VAT deduction only attaches receipt", context do
      # vat_settings intentionally left unset (nil)
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      posted = post_expense!(context, txn)
      expense_id = posted.linked_document.id
      mark_reconciled!(context.tenant.id, txn.id)

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {_task, upload} = qonto_document_task!(context.tenant, extracted, txn)

      assert {:ok, %{record_type: "expense", record_id: ^expense_id, merged: true}} =
               api_approve(context, upload)

      assert count_records(context.tenant.id, VendorBill) == 0
      assert length(attachments(context.tenant.id, expense_id)) == 1

      reconciled_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert reconciled_txn.status == :reconciled
    end
  end

  describe "Task 1: attachment to posted/reconciled BillPayment's unique VendorBill" do
    test "attaches invoice to unique settled VendorBill and upgrades proof from receipt to invoice",
         context do
      vendor = create_vendor!(context, "OVH")
      bill = create_and_post_bill!(context, vendor, "60.00", "receipt")
      txn = create_bank_txn!(context, "-60.00", "EUR", "other")

      {:ok, _payment} =
        BankTransactionMutationService.apply_to_vendor_bill(
          txn,
          bill.id,
          Decimal.new("60.00"),
          context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      # Date 20 days later so ExtractedBill.matches (7-day window) would not match on its own
      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{"total_amount" => 60.0, "invoice_date" => "2026-12-21"}),
          txn
        )

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id, merged: true}} =
               api_approve(context, upload)

      assert bill_id == bill.id
      assert count_records(context.tenant.id, VendorBill) == 1
      # Original receipt attachment + newly attached invoice
      assert length(attachments(context.tenant.id, bill.id)) == 2

      updated_bill = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
      assert updated_bill.metadata["proof"] == "invoice"
      assert updated_bill.payment_status == :paid
    end
  end

  describe "Task 1: fallback when Qonto transaction is ineligible" do
    test "falls back to normal approval on amount mismatch, currency mismatch, excluded, transfer, or missing",
         context do
      # Amount mismatch
      txn_amount = create_bank_txn!(context, "-99.00", "EUR", "expense")
      _posted = post_expense!(context, txn_amount)

      {_task, upload_amount} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 24.0}), txn_amount)

      assert {:ok, %{record_type: "vendor_bill", merged: false}} =
               api_approve(context, upload_amount)

      # Excluded transaction
      txn_excl = create_bank_txn!(context, "-30.00", "EUR", "expense")

      {:ok, txn_excl} =
        Banking.exclude_bank_transaction(txn_excl, %{reason: "dup"},
          tenant: context.tenant.id,
          actor: context.ui_actor
        )

      {_task, upload_excl} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 30.0}), txn_excl)

      assert :none ==
               Repo.with_tenant(context.tenant.id, fn ->
                 QontoMatch.resolve(context.tenant.id, upload_excl, "30.00", "EUR")
               end)

      # Transfer transaction
      txn_xfer = create_bank_txn!(context, "-40.00", "EUR", "transfer_out")

      {_task, upload_xfer} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 40.0}), txn_xfer)

      assert :none ==
               Repo.with_tenant(context.tenant.id, fn ->
                 QontoMatch.resolve(context.tenant.id, upload_xfer, "40.00", "EUR")
               end)

      # Currency mismatch
      txn_usd = create_bank_txn!(context, "-50.00", "USD", "expense")

      {_task, upload_usd} =
        qonto_document_task!(
          context.tenant,
          invoice(%{"total_amount" => 50.0, "currency" => "EUR"}),
          txn_usd
        )

      assert :none ==
               Repo.with_tenant(context.tenant.id, fn ->
                 QontoMatch.resolve(context.tenant.id, upload_usd, "50.00", "EUR")
               end)
    end
  end

  describe "Task 2: automatic VAT switch on posted non-reconciled Expense" do
    test "API approval with deductible VAT (full) unposts Expense, creates & posts VendorBill (44566), and pays it",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      posted = post_expense!(context, txn)
      old_expense_id = posted.linked_document.id

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {task, upload} = qonto_document_task!(context.tenant, extracted, txn)

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id, merged: false}} =
               api_approve(context, upload)

      # Old expense was voided by unpost — no double charge
      old_expense =
        Finance.get_expense!(old_expense_id, tenant: context.tenant.id, authorize?: false)

      assert old_expense.approval_status == :void

      # 44566 account created automatically
      assert %Account{code: "44566", slot: "tax_recoverable"} =
               account_by_slot!(context.tenant, "tax_recoverable")

      # VendorBill created, posted, paid, and has source attachment
      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.approval_status == :approved
      assert bill.payment_status == :paid
      assert Decimal.equal?(bill.subtotal, Decimal.new("100.00"))
      assert Decimal.equal?(bill.tax_amount, Decimal.new("20.00"))
      assert length(attachments(context.tenant.id, bill.id)) == 1

      # BankTransaction is back to :posted as bill_payment
      reposted =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert reposted.status == :posted
      assert reposted.transaction_type == "bill_payment"

      # Task resolved & idempotent retry works
      assert Inbox.get_task!(task.id, tenant: context.tenant.id).status == :resolved

      assert {:ok, %{record_type: "vendor_bill", record_id: ^bill_id, merged: false}} =
               api_approve(context, upload, "vat-retry")

      assert count_records(context.tenant.id, VendorBill) == 1
      assert length(attachments(context.tenant.id, bill.id)) == 1
    end

    test "UI approval with deductible VAT (partial 60%) performs the VAT switch", context do
      set_vat(context.tenant.id, %{"deduction" => "partial", "coefficient" => "60"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      posted = post_expense!(context, txn)
      old_expense_id = posted.linked_document.id

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {task, _upload} = qonto_document_task!(context.tenant, extracted, txn)

      payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "120.00",
        "subtotal" => "100.00",
        "tax_amount" => "20.00",
        "bill_date" => "2026-12-01",
        "metadata" => %{"vat_allocation" => "shared"},
        "lines" => [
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
      }

      assert {:ok,
              %{document_id: bill_id, record_type: "vendor_bill", qonto_action: :vat_switched}} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 context.ui_actor,
                 @ui_request
               )

      assert Finance.get_expense!(old_expense_id, tenant: context.tenant.id, authorize?: false).approval_status ==
               :void

      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.approval_status == :approved
      assert bill.payment_status == :paid

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted
    end

    test "refuses VAT switch cleanly without unposting when VAT deduction is unset or approval is required",
         context do
      # Case 1: VAT deduction unset
      txn1 = create_bank_txn!(context, "-120.00", "EUR", "expense")
      posted1 = post_expense!(context, txn1)

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {task1, upload1} = qonto_document_task!(context.tenant, extracted, txn1)

      assert {:error, :vat_deduction_unset} = api_approve(context, upload1)

      assert Banking.get_bank_transaction!(txn1.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert Finance.get_expense!(posted1.linked_document.id,
               tenant: context.tenant.id,
               authorize?: false
             ).approval_status == :approved

      assert count_records(context.tenant.id, VendorBill) == 0
      assert Inbox.get_task!(task1.id, tenant: context.tenant.id).status == :open

      # Case 2: require_approval blocks auto-posting without unposting
      set_vat(context.tenant.id, %{"deduction" => "full"})
      set_approval_settings(context.tenant.id, %{"vendor_bill" => true})

      assert {:error, :vendor_bill_approval_required} = api_approve(context, upload1, "req-2")

      assert Banking.get_bank_transaction!(txn1.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0
    end
  end

  describe "Task 3: pending transaction matching and resync/rule protection" do
    test "approving a Qonto document on a pending transaction links it as bill_payment, clears rule accounts, and survives Qonto resync and rule evaluation",
         context do
      {:ok, _rule} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: context.tenant.id,
            name: "OVH expense rule",
            rule_type: "merchant",
            priority: 100,
            enabled: true,
            merchant_pattern: "OVH",
            transaction_type: "expense",
            expense_account_id: context.expense_account.id,
            expense_account_code: context.expense_account.code
          },
          tenant: context.tenant.id,
          actor: context.ui_actor
        )

      txn = create_bank_txn!(context, "-84.00", "EUR", "expense")
      assert txn.expense_account_id == context.expense_account.id
      assert txn.metadata["matched_rule"]["rule_name"] == "OVH expense rule"

      {_task, upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 84.0}), txn)

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id, merged: false}} =
               api_approve(context, upload)

      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.approval_status == :draft

      matched_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert matched_txn.status == :pending
      assert matched_txn.transaction_type == "bill_payment"
      assert matched_txn.vendor_id == bill.vendor_id
      assert matched_txn.metadata["matched_vendor_bill_id"] == bill.id
      assert is_nil(matched_txn.expense_account_id)
      assert is_nil(matched_txn.expense_account_code)
      assert is_nil(matched_txn.revenue_account_id)
      assert is_nil(matched_txn.transfer_account_id)
      assert is_nil(matched_txn.metadata["matched_rule"])

      # RuleMatcher must treat it as already categorized and leave it alone
      assert {:ok, :already_categorized, evaluated} =
               RuleMatcher.evaluate_transaction(matched_txn, context.tenant)

      assert evaluated.transaction_type == "bill_payment"
      assert evaluated.metadata["matched_vendor_bill_id"] == bill.id

      # Qonto resync (BankTransaction.ingest) must not overwrite bill_payment or matched_vendor_bill_id
      {:ok, resynced} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: context.tenant.id,
            bank_account_id: context.bank_account.id,
            canonical: %{
              "source_system" => txn.source_system,
              "source_id" => txn.source_id,
              "amount" => Decimal.new("-84.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => "OVH SAS updated",
              "merchant_name" => "OVH",
              "transaction_type" => "expense",
              "metadata" => %{"nativeMetadata" => %{"qonto" => %{"attachmentCount" => 1}}}
            }
          },
          tenant: context.tenant.id,
          authorize?: false
        )

      assert resynced.transaction_type == "bill_payment"
      assert resynced.metadata["matched_vendor_bill_id"] == bill.id
      assert get_in(resynced.metadata, ["nativeMetadata", "qonto", "attachmentCount"]) == 1
      assert is_nil(resynced.expense_account_id)
    end

    test "UI approval as vendor_bill also matches pending Qonto transaction", context do
      txn = create_bank_txn!(context, "-55.00", "EUR", "expense")

      {task, _upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 55.0}), txn)

      payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "55.00",
        "bill_date" => "2026-12-01",
        "lines" => [
          %{
            "line_key" => "l1",
            "description" => "OVH",
            "amount" => "55.00",
            "account_id" => context.expense_account.id
          }
        ]
      }

      assert {:ok, %{document_id: bill_id, qonto_action: :linked_pending}} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 context.ui_actor,
                 @ui_request
               )

      matched_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert matched_txn.transaction_type == "bill_payment"
      assert matched_txn.metadata["matched_vendor_bill_id"] == bill_id
    end

    test "Qonto resync after post -> unpost preserves both matched_vendor_bill_id and bank_unpost_attempt_id",
         context do
      txn = create_bank_txn!(context, "-70.00", "EUR", "expense")

      {_task, upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 70.0}), txn)

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id}} =
               api_approve(context, upload)

      matched_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert {:ok, %{bank_transaction: posted_txn}} =
               BankTransactionMutationService.post(matched_txn, context.tenant,
                 actor: context.ui_actor,
                 surface: :ui
               )

      assert {:ok, %{bank_transaction: unposted_txn}} =
               BankTransactionMutationService.unpost(posted_txn, context.tenant,
                 actor: context.ui_actor,
                 surface: :ui
               )

      unpost_attempt_id = unposted_txn.metadata["bank_unpost_attempt_id"]
      unpost_digest = unposted_txn.metadata["bank_unpost_authority_digest"]
      assert is_binary(unpost_attempt_id)
      assert is_binary(unpost_digest)

      {:ok, resynced} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: context.tenant.id,
            bank_account_id: context.bank_account.id,
            canonical: %{
              "source_system" => txn.source_system,
              "source_id" => txn.source_id,
              "amount" => Decimal.new("-70.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => txn.description,
              "merchant_name" => txn.merchant_name,
              "transaction_type" => "expense",
              "metadata" => %{}
            }
          },
          tenant: context.tenant.id,
          authorize?: false
        )

      assert resynced.transaction_type == "bill_payment"
      assert resynced.metadata["matched_vendor_bill_id"] == bill_id
      assert resynced.metadata["bank_unpost_attempt_id"] == unpost_attempt_id
      assert resynced.metadata["bank_unpost_authority_digest"] == unpost_digest
    end

    test "reconciled single-bill BillPayment attaches invoice and upgrades proof; multi-bill BillPayment falls back",
         context do
      vendor = create_vendor!(context, "OVH")
      bill = create_and_post_bill!(context, vendor, "60.00", "receipt")
      txn = create_bank_txn!(context, "-60.00", "EUR", "bill_payment")

      {:ok, %{bank_transaction: posted_txn, linked_document: %BillPayment{id: bp_id}}} =
        BankTransactionMutationService.apply_to_vendor_bill(
          txn,
          bill.id,
          Decimal.new("60.00"),
          context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      mark_reconciled!(context.tenant.id, posted_txn.id)

      {_task, upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 60.0}), posted_txn)

      bill_id = bill.id

      assert {:ok, %{record_type: "vendor_bill", record_id: ^bill_id, merged: true}} =
               api_approve(context, upload, "reconciled-bp")

      assert count_records(context.tenant.id, VendorBill) == 1

      assert Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id).metadata[
               "proof"
             ] == "invoice"

      # Multi-bill BillPayment: add a second active :settles edge on the same BillPayment
      bill2 = create_and_post_bill!(context, vendor, "60.00", "invoice")

      Repo.with_tenant(context.tenant.id, fn ->
        DocumentEdge
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: context.tenant.id,
          source_document_type: "bill_payment",
          source_document_id: bp_id,
          target_document_type: "vendor_bill",
          target_document_id: bill2.id,
          edge_type: :settles,
          metadata: %{"application_status" => "active"}
        })
        |> Ash.create!(authorize?: false, tenant: context.tenant.id)
      end)

      {_task_multi, upload_multi} =
        qonto_document_task!(
          context.tenant,
          invoice(%{"total_amount" => 60.0, "invoice_number" => "F-MULTI-1"}),
          posted_txn
        )

      assert :none ==
               Repo.with_tenant(context.tenant.id, fn ->
                 QontoMatch.resolve(context.tenant.id, upload_multi, Decimal.new("60.00"), "EUR")
               end)
    end

    test "API approval of a snoozed Qonto task triggering VAT switch succeeds", context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      {task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      {:ok, _snoozed} =
        Inbox.snooze_task(
          task,
          %{until: DateTime.add(DateTime.utc_now(), 3600, :second)},
          tenant: context.tenant.id,
          actor: context.ui_actor
        )

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id, merged: false}} =
               api_approve(context, upload, "snoozed-vat")

      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.approval_status == :approved
      assert bill.payment_status == :paid
    end

    test "VAT switch on an inactive bank account returns :bank_transaction_bank_account_inactive without unposting",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      Repo.with_tenant(context.tenant.id, fn ->
        Repo.query!(
          "UPDATE finance_bank_accounts SET status = 'closed' WHERE id = $1",
          [Ecto.UUID.dump!(context.bank_account.id)]
        )
      end)

      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      assert {:error, :bank_transaction_bank_account_inactive} =
               api_approve(context, upload, "inactive-bank")

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0
    end

    test "non-Qonto resolved UI task rejects cross-kind retry and Qonto UI retry rejects tampered completion digest",
         context do
      # 1) Non-Qonto receipt resolved as :vendor_bill must reject cross-kind retry as :expense
      {task_plain, _upload_plain} =
        document_task!(context.tenant, %{
          "document_type" => "receipt",
          "merchant_name" => "OVH",
          "receipt_date" => "2026-12-01",
          "currency" => "EUR",
          "receipt_total" => 40.0
        })

      bill_payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "40.00",
        "bill_date" => "2026-12-01",
        "lines" => [
          %{
            "line_key" => "l1",
            "description" => "OVH",
            "amount" => "40.00",
            "account_id" => context.expense_account.id
          }
        ]
      }

      assert {:ok, %{document_id: _id}} =
               DocumentApproval.approve(
                 context.tenant,
                 task_plain.id,
                 :vendor_bill,
                 bill_payload,
                 context.ui_actor,
                 @ui_request
               )

      assert {:error, :document_approval_task_terminal} =
               DocumentApproval.approve(
                 context.tenant,
                 task_plain.id,
                 :expense,
                 %{
                   "amount" => "40.00",
                   "currency" => "EUR",
                   "expense_date" => "2026-12-01",
                   "description" => "OVH",
                   "expense_account_id" => context.expense_account.id,
                   "payment_account_id" => account_by_slot!(context.tenant, "cash").id,
                   "lines" => [
                     %{
                       "line_key" => "l1",
                       "description" => "OVH",
                       "amount" => "40.00",
                       "expense_account_id" => context.expense_account.id
                     }
                   ]
                 },
                 context.ui_actor,
                 @ui_request
               )

      # 2) Same-kind (:vendor_bill -> :vendor_bill) Qonto retry with tampered completion digest must fail
      txn = create_bank_txn!(context, "-33.00", "EUR", "expense")

      {task_qonto, _upload_qonto} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 33.0}), txn)

      qonto_bill_payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "33.00",
        "bill_date" => "2026-12-01",
        "lines" => [
          %{
            "line_key" => "l1",
            "description" => "OVH",
            "amount" => "33.00",
            "account_id" => context.expense_account.id
          }
        ]
      }

      assert {:ok, %{document_id: _bill_id, qonto_action: :linked_pending}} =
               DocumentApproval.approve(
                 context.tenant,
                 task_qonto.id,
                 :vendor_bill,
                 qonto_bill_payload,
                 context.ui_actor,
                 @ui_request
               )

      Repo.with_tenant(context.tenant.id, fn ->
        Repo.query!(
          "UPDATE inbox_tasks SET metadata = jsonb_set(metadata, '{document_approval_completion,digest}', '\"tampered\"') WHERE id = $1",
          [Ecto.UUID.dump!(task_qonto.id)]
        )
      end)

      assert {:error, :document_approval_target_changed} =
               DocumentApproval.approve(
                 context.tenant,
                 task_qonto.id,
                 :vendor_bill,
                 qonto_bill_payload,
                 context.ui_actor,
                 @ui_request
               )
    end

    test "upgrading proof on an approved reconciled VendorBill updates metadata off-ledger without enqueuing RunPoliciesWorker even in a closed period",
         context do
      vendor = create_vendor!(context, "OVH")
      bill = create_and_post_bill!(context, vendor, "60.00", "receipt")
      txn = create_bank_txn!(context, "-60.00", "EUR", "bill_payment")

      {:ok, %{bank_transaction: posted_txn}} =
        BankTransactionMutationService.apply_to_vendor_bill(
          txn,
          bill.id,
          Decimal.new("60.00"),
          context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      mark_reconciled!(context.tenant.id, posted_txn.id)

      # Close the accounting period covering bill_date and drain any pre-existing Oban jobs
      close_books!(context.tenant.id, ~D[2026-12-31])
      Repo.query!("DELETE FROM oban_jobs")

      versions_before = count_records(context.tenant.id, CanonicalVersion)
      entries_before = count_records(context.tenant.id, JournalEntry)

      {_task, upload} =
        qonto_document_task!(context.tenant, invoice(%{"total_amount" => 60.0}), posted_txn)

      bill_id = bill.id

      assert {:ok, %{record_type: "vendor_bill", record_id: ^bill_id, merged: true}} =
               api_approve(context, upload, "off-ledger-upgrade")

      reloaded = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
      assert reloaded.metadata["proof"] == "invoice"
      assert count_records(context.tenant.id, CanonicalVersion) == versions_before
      assert count_records(context.tenant.id, JournalEntry) == entries_before
      refute_enqueued(worker: RunPoliciesWorker)
    end

    test "VAT switch refuses cleanly without unposting when bill_date is in a closed accounting period",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      close_books!(context.tenant.id, ~D[2026-11-30])

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_date" => "2026-11-28",
            "due_date" => "2026-12-28",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      assert {:error, {:period_closed, ~D[2026-11-28]}} =
               api_approve(context, upload, "closed-bill-date")

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0
    end

    test "second Qonto document on an already matched pending transaction attaches to the existing draft bill and upgrades proof (API and UI)",
         context do
      # API path: receipt first (merchant name differs, date > 7 days earlier), then invoice PDF
      txn_api = create_bank_txn!(context, "-84.00", "EUR", "expense")

      {_task1, upload1} =
        qonto_document_task!(
          context.tenant,
          %{
            "document_type" => "receipt",
            "merchant_name" => "RESTAURANT LE BISTROT",
            "receipt_date" => "2026-11-15",
            "currency" => "EUR",
            "receipt_total" => 84.0
          },
          txn_api
        )

      assert {:ok, %{record_type: "vendor_bill", record_id: bill_id, merged: false}} =
               api_approve(context, upload1, "pending-first-receipt")

      assert Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id).metadata[
               "proof"
             ] == "receipt"

      {_task2, upload2} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "vendor_name" => "SARL BISTROT PARIS",
            "invoice_date" => "2026-12-01",
            "invoice_number" => "F-BISTROT-84",
            "total_amount" => 84.0
          }),
          txn_api
        )

      assert {:ok, %{record_type: "vendor_bill", record_id: ^bill_id, merged: true}} =
               api_approve(context, upload2, "pending-second-invoice")

      assert count_records(context.tenant.id, VendorBill) == 1

      assert Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id).metadata[
               "proof"
             ] == "invoice"

      assert length(attachments(context.tenant.id, bill_id)) == 2

      txn_api_reloaded =
        Banking.get_bank_transaction!(txn_api.id, tenant: context.tenant.id, authorize?: false)

      assert txn_api_reloaded.metadata["matched_vendor_bill_id"] == bill_id

      # UI path: second Qonto document on another pending matched transaction attaches without duplicate
      txn_ui = create_bank_txn!(context, "-51.00", "EUR", "expense")

      {task_ui1, _upload_ui1} =
        qonto_document_task!(
          context.tenant,
          %{
            "document_type" => "receipt",
            "merchant_name" => "CAFE CENTRAL",
            "receipt_date" => "2026-11-20",
            "currency" => "EUR",
            "receipt_total" => 51.0
          },
          txn_ui
        )

      assert {:ok, %{document_id: ui_bill_id, qonto_action: :linked_pending}} =
               DocumentApproval.approve(
                 context.tenant,
                 task_ui1.id,
                 :vendor_bill,
                 %{
                   "vendor_name" => "CAFE CENTRAL",
                   "currency" => "EUR",
                   "total_amount" => "51.00",
                   "bill_date" => "2026-11-20",
                   "lines" => [
                     %{
                       "line_key" => "l1",
                       "description" => "CAFE CENTRAL",
                       "amount" => "51.00",
                       "account_id" => context.expense_account.id
                     }
                   ]
                 },
                 context.ui_actor,
                 %{@ui_request | request_id: "pending-ui-1"}
               )

      {task_ui2, _upload_ui2} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "vendor_name" => "CENTRAL SAS",
            "invoice_date" => "2026-12-01",
            "invoice_number" => "F-CENTRAL-51",
            "total_amount" => 51.0
          }),
          txn_ui
        )

      assert {:ok, %{document_id: ^ui_bill_id, merged: true, qonto_action: :attached_bill}} =
               DocumentApproval.approve(
                 context.tenant,
                 task_ui2.id,
                 :vendor_bill,
                 %{
                   "vendor_name" => "CENTRAL SAS",
                   "currency" => "EUR",
                   "total_amount" => "51.00",
                   "bill_date" => "2026-12-01",
                   "lines" => []
                 },
                 context.ui_actor,
                 %{@ui_request | request_id: "pending-ui-2"}
               )

      assert count_records(context.tenant.id, VendorBill) == 2

      assert Procurement.get_canonical_vendor_bill!(ui_bill_id, tenant: context.tenant.id).metadata[
               "proof"
             ] == "invoice"

      assert length(attachments(context.tenant.id, ui_bill_id)) == 2
    end

    test "QontoMatch.carries_vat?/3 matches VatPurchaseLines semantics on zero tax_amount fields and TTC lines" do
      assert QontoMatch.carries_vat?(
               [%{"line_type" => "tax", "tax_amount" => "0.00", "amount" => "20.00"}],
               nil,
               "120.00"
             )

      # Header tax over TTC charge lines (sum(charges) == total) is already inside the total
      refute QontoMatch.carries_vat?(
               [%{"description" => "TTC", "amount" => "120.00"}],
               "20.00",
               "120.00"
             )

      # Header tax over HT charge lines (sum(charges) + tax == total) carries VAT
      assert QontoMatch.carries_vat?(
               [%{"description" => "HT", "amount" => "100.00"}],
               "20.00",
               "120.00"
             )

      # Header tax with no lines or nil total does not split VAT (parity with VatPurchaseLines)
      refute QontoMatch.carries_vat?([], "20.00", nil)
      refute QontoMatch.carries_vat?([], "20.00", "120.00")

      # Tax line with zero amount and non-zero tax_amount does not split VAT in VatPurchaseLines
      refute QontoMatch.carries_vat?(
               [%{"line_type" => "tax", "amount" => "0.00", "tax_amount" => "20.00"}],
               nil,
               "120.00"
             )
    end

    test "VAT switch refuses cleanly when bank transaction posted_at is in a closed period",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)
      close_books!(context.tenant.id, ~D[2026-12-01])

      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_date" => "2026-12-05",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      assert {:error, {:period_closed, ~D[2026-12-01]}} =
               api_approve(context, upload, "closed-pay")

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0
    end

    test "second Qonto document on :pending txn linked to an already-approved bill upgrades proof off-ledger",
         context do
      txn = create_bank_txn!(context, "-66.00", "EUR", "expense")

      {_receipt_task, receipt_upload} =
        qonto_document_task!(
          context.tenant,
          %{
            "document_type" => "receipt",
            "merchant_name" => "OVH",
            "receipt_date" => "2026-12-01",
            "currency" => "EUR",
            "receipt_total" => 66.0
          },
          txn
        )

      assert {:ok, %{record_id: bill_id, record_type: "vendor_bill"}} =
               api_approve(context, receipt_upload, "pending-approved-1")

      {:ok, _approved} =
        VendorBillAutoPost.ensure_posted(bill_id, context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      close_books!(context.tenant.id, ~D[2026-12-01])
      Repo.query!("DELETE FROM oban_jobs")
      versions_before = count_records(context.tenant.id, CanonicalVersion)

      {_invoice_task, invoice_upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "vendor_name" => "OVH SAS",
            "invoice_date" => "2026-12-01",
            "total_amount" => 66.0
          }),
          txn
        )

      assert {:ok, %{record_id: ^bill_id, record_type: "vendor_bill", merged: true}} =
               api_approve(context, invoice_upload, "pending-approved-2")

      refute_enqueued(worker: RunPoliciesWorker)
      assert count_records(context.tenant.id, CanonicalVersion) == versions_before

      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.metadata["proof"] == "invoice"

      reloaded_txn =
        Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

      assert reloaded_txn.status == :pending
      assert reloaded_txn.metadata["matched_vendor_bill_id"] == bill_id
      assert count_records(context.tenant.id, VendorBill) == 1
    end

    test "posted Expense matched via edge_type :matches only attaches receipt and never triggers a VAT switch",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      # Create an existing standalone Expense and match it to a bank transaction (:matches edge)
      {:ok, exp_result} =
        ExpenseWorkflow.process(
          context.tenant,
          %{
            "source_system" => "api",
            "source_id" => "standalone-exp-#{System.unique_integer([:positive])}",
            "expense_id" => "standalone-exp-#{System.unique_integer([:positive])}",
            "amount" => "120.00",
            "currency" => "EUR",
            "expense_date" => "2026-12-01",
            "description" => "Standalone OVH expense",
            "approval_status" => "approved",
            "expense_account_id" => context.expense_account.id,
            "payment_account_id" => context.bank_gl.id,
            "metadata" => %{}
          },
          actor: context.ui_actor,
          actor_provenance: [
            surface: :ui,
            action: :create,
            idempotency_key: "standalone-exp-#{System.unique_integer([:positive])}",
            idempotency_scope: "expense:test:standalone",
            executor_id: "DocumentApprovalQontoTest/standalone"
          ],
          quarantine?: false,
          reactor_async?: false,
          workflow_tracking?: false
        )

      expense_id = exp_result.document_id
      txn = create_bank_txn!(context, "-120.00", "EUR", "bill_payment")

      {:ok, %{bank_transaction: matched_txn}} =
        BankTransactionMutationService.apply_to_expense(
          txn,
          expense_id,
          context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          matched_txn
        )

      preview =
        QontoMatch.preview(
          context.tenant,
          upload,
          "120.00",
          "EUR",
          [%{"line_type" => "tax", "amount" => "20.00"}],
          "shared",
          "20.00"
        )

      assert preview.action == :attach_expense
      assert preview.target.id == expense_id

      assert {:ok, %{record_type: "expense", record_id: ^expense_id, merged: true}} =
               api_approve(context, upload, "matched-expense-no-vat-switch")

      assert count_records(context.tenant.id, VendorBill) == 0
      assert count_records(context.tenant.id, BillPayment) == 0

      expense = TenantRecords.get!(context.tenant.id, Expense, expense_id)
      assert expense.approval_status == :approved
      assert length(attachments(context.tenant.id, expense_id)) == 1
    end

    test "VAT switch rejects malformed OCR invoice_date during preflight without unposting or creating 44566",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      {_task, upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_date" => "18/12/2026",
            "due_date" => "31/12/2026",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      assert {:error, {:invalid_payload, errors}} =
               api_approve(context, upload, "bad-ocr-date")

      assert Map.has_key?(errors, :bill_date) or Map.has_key?(errors, :document_date)

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0

      assert is_nil(
               Account
               |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
               |> Ash.read_one!(tenant: context.tenant.id)
             )
    end

    test "QontoMatch.resolve_vendor_uuid/3 verifies Vendor.id existence and falls back to source_id for external UUIDs",
         context do
      external_uuid = Ecto.UUID.generate()

      {:ok, xero_vendor} =
        Ledger.create_canonical_vendor(
          %{
            tenant_id: context.tenant.id,
            canonical: %{
              "source_system" => "xero",
              "source_id" => external_uuid,
              "name" => "Xero Supplier"
            }
          },
          tenant: context.tenant.id,
          actor: context.ui_actor
        )

      # Existing internal Vendor.id resolves directly
      assert QontoMatch.resolve_vendor_uuid(context.tenant.id, xero_vendor.id) == xero_vendor.id

      # External UUID stored as source_id resolves to the internal Vendor.id (not the raw external UUID)
      assert QontoMatch.resolve_vendor_uuid(context.tenant.id, external_uuid,
               source_system: "xero"
             ) == xero_vendor.id

      # Unknown UUID not present in finance_vendors returns nil instead of risking an FK violation
      assert is_nil(QontoMatch.resolve_vendor_uuid(context.tenant.id, Ecto.UUID.generate()))

      # Vendor.id belonging to another tenant is isolated and returns nil
      other_tenant =
        TenantsFixtures.tenant_fixture(%{with_default_chart: false, name: "Other Tenant"})

      assert is_nil(QontoMatch.resolve_vendor_uuid(other_tenant.id, xero_vendor.id))
    end

    test "execute_vat_switch serializes two competing documents on the same posted bank transaction",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      vat_doc = fn number ->
        invoice(%{
          "invoice_number" => number,
          "invoice_date" => "2026-12-01",
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [
            %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
          ]
        })
      end

      {_task1, upload1} = qonto_document_task!(context.tenant, vat_doc.("F-LOCK-1"), txn)
      {_task2, upload2} = qonto_document_task!(context.tenant, vat_doc.("F-LOCK-2"), txn)

      parent = self()
      lock_id = {:qonto_vat_switch, context.tenant.id, txn.id}

      holder =
        spawn_link(fn ->
          :global.trans({lock_id, self()}, fn ->
            send(parent, :lock_acquired)

            receive do
              :release_lock -> :ok
            end
          end)
        end)

      assert_receive :lock_acquired, 1_000

      # Both competing tasks enter execute_vat_switch concurrently and wait on the txn lock
      t1 = Task.async(fn -> api_approve(context, upload1, "txn-race-1") end)
      t2 = Task.async(fn -> api_approve(context, upload2, "txn-race-2") end)

      refute Task.yield(t1, 100)
      refute Task.yield(t2, 100)

      send(holder, :release_lock)

      results = [
        {upload1, Task.await(t1, 5_000)},
        {upload2, Task.await(t2, 5_000)}
      ]

      assert [{_winner_upload, {:ok, %{record_type: "vendor_bill", record_id: bill_id}}}] =
               Enum.filter(results, fn {_u, res} -> match?({:ok, _}, res) end)

      assert [{loser_upload, {:error, :document_approval_target_changed}}] =
               Enum.filter(results, fn {_u, res} -> match?({:error, _}, res) end)

      assert count_records(context.tenant.id, VendorBill) == 1
      assert count_records(context.tenant.id, BillPayment) == 1

      # Retrying the losing document now cleanly attaches it to the newly created bill
      assert {:ok, %{record_type: "vendor_bill", record_id: ^bill_id, merged: true}} =
               api_approve(context, loser_upload, "txn-race-retry")

      assert count_records(context.tenant.id, VendorBill) == 1
    end

    test "UI VAT switch rejects :accountant without finance:write before provisioning 44566 or unposting",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      {accountant_user, _t, accountant_tu} =
        AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant, role: :accountant})

      accountant_actor = Actor.new(accountant_user, context.tenant, accountant_tu)

      {task, _upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_number" => "F-ACC-1",
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "120.00",
        "subtotal" => "100.00",
        "tax_amount" => "20.00",
        "bill_date" => "2026-12-01",
        "metadata" => %{"vat_allocation" => "shared"},
        "lines" => [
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
            "amount" => "20.00"
          }
        ]
      }

      assert {:error, :forbidden} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 accountant_actor,
                 @ui_request
               )

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted

      assert count_records(context.tenant.id, VendorBill) == 0

      assert is_nil(
               Account
               |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
               |> Ash.read_one!(tenant: context.tenant.id)
             )
    end

    test "UI VAT switch succeeds end-to-end when default expense slot is unset but charge line has explicit account_id",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})

      # Remove default expense slot before posting while lines carry an explicit account_id
      Repo.query!(
        "UPDATE finance_accounts SET slot = NULL WHERE tenant_id = $1 AND slot = 'expense'",
        [Ecto.UUID.dump!(context.tenant.id)]
      )

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      post_expense!(context, txn)

      {task, _upload} =
        qonto_document_task!(
          context.tenant,
          invoice(%{
            "invoice_number" => "F-NO-EXP-SLOT-1",
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [
              %{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}
            ]
          }),
          txn
        )

      payload = %{
        "vendor_name" => "OVH",
        "currency" => "EUR",
        "total_amount" => "120.00",
        "subtotal" => "100.00",
        "tax_amount" => "20.00",
        "bill_date" => "2026-12-01",
        "metadata" => %{"vat_allocation" => "shared"},
        "lines" => [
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
            "amount" => "20.00"
          }
        ]
      }

      assert {:ok, %{qonto_action: :vat_switched, document_id: bill_id}} =
               DocumentApproval.approve(
                 context.tenant,
                 task.id,
                 :vendor_bill,
                 payload,
                 context.ui_actor,
                 @ui_request
               )

      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert bill.approval_status == :approved
      assert bill.payment_status == :paid

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false).status ==
               :posted
    end

    test "VAT switch does not provision account 44566 when unpost fails with bank_unpost_target_head_changed",
         context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      %{bank_transaction: posted_txn, linked_document: expense} = post_expense!(context, txn)

      # Edit the linked expense after bank posting so unpost/3 rejects with head-changed.
      {:ok, _updated} =
        ExpenseWorkflow.process(
          context.tenant,
          %{
            "source_system" => expense.source_system,
            "source_id" => expense.source_id,
            "connection_id" => expense.connection_id,
            "expense_id" => expense.source_id,
            "amount" => Decimal.to_string(expense.amount),
            "currency" => expense.currency,
            "expense_date" => Date.to_iso8601(expense.expense_date),
            "description" => "Edited after posting",
            "approval_status" => "approved",
            "expense_account_id" => expense.expense_account_id,
            "payment_account_id" => expense.payment_account_id,
            "metadata" => expense.metadata || %{}
          },
          action: :update,
          actor: context.ui_actor,
          actor_provenance: [
            surface: :ui,
            action: :update,
            target_document_id: expense.id,
            idempotency_key: "edit-exp-#{System.unique_integer([:positive])}",
            idempotency_scope: "expense:test:edit",
            executor_id: "DocumentApprovalQontoTest/edit"
          ],
          quarantine?: false,
          reactor_async?: false,
          workflow_tracking?: false
        )

      extracted =
        invoice(%{
          "total_amount" => 120.0,
          "subtotal" => 100.0,
          "tax_amount" => 20.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
        })

      {_task, upload} = qonto_document_task!(context.tenant, extracted, posted_txn)

      assert {:error, :bank_unpost_target_head_changed} =
               api_approve(context, upload, "unpost-fail")

      assert is_nil(
               Account
               |> Ash.Query.for_read(:by_slot, %{slot: "tax_recoverable"})
               |> Ash.read_one!(tenant: context.tenant.id)
             )
    end
  end

  # Helpers

  defp close_books!(tenant_id, %Date{} = date) do
    Repo.query!(
      "UPDATE tenants SET books_closed_through = $1, closing_date_enforcement = 'hard_block' WHERE id = $2",
      [date, Ecto.UUID.dump!(tenant_id)]
    )
  end

  defp set_approval_settings(tenant_id, settings) do
    Repo.query!("UPDATE tenants SET approval_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
  end

  defp api_actor(client) do
    Actor.for_api_client(client.tenant,
      scopes: client.scopes,
      api_client_id: client.id,
      api_client_name: client.name
    )
  end

  defp api_request(client, suffix) do
    %{
      request_id: "qonto-api-req-#{suffix}",
      session_digest: :crypto.hash(:sha256, client.id) |> Base.encode16(case: :lower)
    }
  end

  defp api_approve(context, upload, suffix \\ "1") do
    Approval.approve(
      context.tenant,
      upload,
      api_actor(context.client),
      api_request(context.client, suffix)
    )
  end

  defp invoice(overrides) do
    Map.merge(
      %{
        "document_type" => "invoice",
        "vendor_name" => "OVH",
        "customer_name" => "Conciergerie Dev",
        "invoice_number" => "F-2026-#{System.unique_integer([:positive])}",
        "invoice_date" => "2026-12-01",
        "due_date" => "2026-12-31",
        "currency" => "EUR",
        "total_amount" => 24.0
      },
      overrides
    )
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

    updated_upload = %{upload | meta: meta}
    {task, updated_upload}
  end

  describe "Qonto automation" do
    setup context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      vendor = create_vendor!(context, "OVH")
      create_and_post_bill!(context, vendor, "11.00", "invoice")
      %{vendor: vendor}
    end

    test "is off by default and its preview changes nothing", context do
      txn = known_expense!(context, "-24.00")
      create_bank_txn!(context, "-7.00", "EUR", "expense")
      create_bank_txn!(context, "-8.00", "EUR", "expense")
      linked = create_bank_txn!(context, "-120.00", "EUR", "expense")
      {task, _upload} = qonto_document_task!(context.tenant, taxed_invoice(), linked)

      assert QontoAutomation.preview(tenant(context)) == %{
               documents: 1,
               documents_left: [],
               expenses: 1,
               recognized: 0,
               without_account: 3,
               vendors_without_account: 1
             }

      assert QontoAutomation.run(tenant(context)) == %{documents: 0, expenses: 0, recognized: 0}
      assert status(context, txn) == :pending
      assert Inbox.get_task!(task.id, tenant: context.tenant.id).status == :open
    end

    test "approves the linked document, then posts its transaction as the bill's payment",
         context do
      automate!(context, ["approve_documents", "post_expenses"])
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      {task, _upload} = qonto_document_task!(context.tenant, taxed_invoice(), txn)

      assert QontoAutomation.run(tenant(context)) == %{documents: 1, expenses: 1, recognized: 0}
      assert Inbox.get_task!(task.id, tenant: context.tenant.id).status == :resolved
      assert status(context, txn) == :posted
      assert count_records(context.tenant.id, Expense) == 0
      assert QontoAutomation.run(tenant(context)) == %{documents: 0, expenses: 0, recognized: 0}
    end

    test "an expense posted before its document comes becomes a bill with its VAT", context do
      automate!(context, ["approve_documents", "post_expenses"])
      txn = known_expense!(context, "-120.00")
      assert QontoAutomation.run(tenant(context)) == %{documents: 0, expenses: 1, recognized: 0}

      qonto_document_task!(context.tenant, taxed_invoice(), txn)
      assert QontoAutomation.run(tenant(context)) == %{documents: 1, expenses: 0, recognized: 0}
      assert status(context, txn) == :posted

      assert [%{approval_status: :void}] =
               TenantRecords.all(context.tenant.id, from(e in Expense))
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "takes the VAT and the vendor of the rule, even set after it recognized the transaction",
         context do
      {:ok, rule} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: context.tenant.id,
            name: "OVH",
            merchant_pattern: "OVH",
            transaction_type: "expense",
            expense_account_id: context.expense_account.id
          },
          tenant: context.tenant.id
        )

      txn = create_bank_txn!(context, "-78.00", "EUR", "expense")
      assert %{"rule_id" => _} = txn.metadata["matched_rule"]

      vendor = create_vendor!(context, "OVH Groupe")

      Banking.update_bank_transaction_rule!(
        rule,
        %{vat_rate: Decimal.new(20), vendor_id: vendor.id},
        tenant: context.tenant.id,
        authorize?: false
      )

      {:ok, recoverable} =
        Accounts.ensure(context.tenant.id, "tax_recoverable", context.ui_actor)

      automate!(context, ["approve_documents", "post_expenses"])

      assert QontoAutomation.run(tenant(context), existing: true) == %{
               documents: 0,
               expenses: 1,
               recognized: 0
             }

      drain_policies()

      [expense] = TenantRecords.all(context.tenant.id, from(e in Expense))
      assert Decimal.equal?(expense.amount, "78.00")
      assert expense.vendor_id == vendor.id

      assert Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id).vendor_id ==
               vendor.id

      assert [entry] = entries(context, expense.id)
      assert entry.memo =~ "(OVH Groupe)"

      assert debits(context, entry) == %{
               context.expense_account.id => "65.00",
               recoverable.id => "13.00"
             }

      # The invoice, when it comes, still replaces the estimate.
      qonto_document_task!(
        context.tenant,
        Map.merge(taxed_invoice(), %{
          "total_amount" => 78.0,
          "subtotal" => 65.0,
          "tax_amount" => 13.0,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 65.0, "tax_amount" => 13.0}]
        }),
        txn
      )

      assert QontoAutomation.run(tenant(context), existing: true) == %{
               documents: 1,
               expenses: 0,
               recognized: 0
             }

      assert [%{approval_status: :void}] =
               TenantRecords.all(context.tenant.id, from(e in Expense))
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "a sales rule's VAT leaves the revenue, and can be unposted", context do
      revenue_account = account_by_slot!(context.tenant, "revenue")

      Banking.create_bank_transaction_rule!(
        %{
          tenant_id: context.tenant.id,
          name: "OVH",
          merchant_pattern: "OVH",
          transaction_type: "deposit",
          revenue_account_id: revenue_account.id,
          vat_rate: Decimal.new(20)
        },
        tenant: context.tenant.id,
        authorize?: false
      )

      txn = create_bank_txn!(context, "10200.00", "EUR", "deposit")
      command = [actor: context.ui_actor, surface: :ui]

      assert {:ok, posted} = BankTransactionMutationService.post(txn, context.tenant, command)
      drain_policies()

      {:ok, collected} = Accounts.ensure(context.tenant.id, "tax", context.ui_actor)
      assert [entry] = entries(context, posted.document_id)
      assert debits(context, entry) == %{context.bank_account.gl_account_id => "10200.00"}

      assert credits(context, entry) == %{
               revenue_account.id => "8500.00",
               collected.id => "1700.00"
             }

      assert {:ok, _} =
               BankTransactionMutationService.unpost(
                 posted.bank_transaction,
                 context.tenant,
                 command
               )

      # Made a refund by hand, it no longer takes the sales rule's VAT.
      {:ok, refund} =
        Banking.categorize_bank_transaction(
          create_bank_txn!(context, "60.00", "EUR", "deposit"),
          %{transaction_type: "refund", expense_account_id: context.expense_account.id},
          tenant: context.tenant.id,
          actor: context.ui_actor
        )

      assert %{"rule_id" => _} = refund.metadata["matched_rule"]
      assert {:ok, posted} = BankTransactionMutationService.post(refund, context.tenant, command)
      drain_policies()
      assert [entry] = entries(context, posted.document_id)
      assert credits(context, entry) == %{context.expense_account.id => "60.00"}
    end

    test "a rule's VAT waits for the company to say whether it deducts it", context do
      set_vat(context.tenant.id, %{})

      Banking.create_bank_transaction_rule!(
        %{
          tenant_id: context.tenant.id,
          name: "OVH",
          merchant_pattern: "OVH",
          transaction_type: "expense",
          expense_account_id: context.expense_account.id,
          vat_rate: Decimal.new(20)
        },
        tenant: context.tenant.id,
        authorize?: false
      )

      txn = create_bank_txn!(context, "-78.00", "EUR", "expense")

      assert {:error, :vat_deduction_unset} =
               BankTransactionMutationService.post(txn, context.tenant,
                 actor: context.ui_actor,
                 surface: :ui
               )
    end

    test "posts neither older transactions, nor money coming in, nor an unknown account",
         context do
      old = known_expense!(context, "-24.00")
      automate!(context, ["post_expenses"])
      deposit = create_bank_txn!(context, "50.00", "EUR", "deposit")
      unknown = create_bank_txn!(context, "-9.00", "EUR", "expense")

      assert QontoAutomation.run(tenant(context)) == %{documents: 0, expenses: 0, recognized: 0}
      for txn <- [old, deposit, unknown], do: assert(status(context, txn) == :pending)
    end

    test "posts the sales, refunds and transfers a rule recognizes, once", context do
      rules!(context)
      automate!(context, ["post_recognized"])

      recognized =
        for {amount, type} <- [
              {"1200.00", "deposit"},
              {"60.00", "deposit"},
              {"-500.00", "expense"}
            ],
            do: create_bank_txn!(context, amount, "EUR", type)

      assert Enum.map(recognized, & &1.transaction_type) == ~w(deposit refund transfer_out)
      assert QontoAutomation.preview(tenant(context)).recognized == 3

      assert QontoAutomation.run(tenant(context)) ==
               %{documents: 0, expenses: 0, recognized: 3}

      for txn <- recognized do
        assert status(context, txn) == :posted

        {:ok, _} =
          BankTransactionMutationService.unpost(reload(context, txn), context.tenant,
            actor: context.ui_actor,
            surface: :ui
          )
      end

      assert %{recognized: 0} = QontoAutomation.run(tenant(context))
      for txn <- recognized, do: assert(status(context, txn) == :pending)
    end

    test "leaves money no enabled rule recognizes, or that an invoice awaits", context do
      rules!(context)
      older = create_bank_txn!(context, "1100.00", "EUR", "deposit")
      automate!(context, ["post_recognized"])

      invoiced = create_bank_txn!(context, "1200.00", "EUR", "deposit")

      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: context.tenant.id,
        source_system: "test",
        source_id: Ecto.UUID.generate(),
        document_type: "finance.invoice",
        approval_status: :approved,
        currency: "EUR",
        total_amount: Decimal.new("1200"),
        balance_due: Decimal.new("1200"),
        document_date: ~D[2026-12-01],
        effective_date: ~D[2026-12-01],
        recorded_at: ~U[2026-12-01 12:00:00Z]
      })
      |> Ash.create!(tenant: context.tenant.id, authorize?: false)

      disabled = create_bank_txn!(context, "-500.00", "EUR", "expense")

      for %{transaction_type: "transfer_out"} = rule <-
            Banking.list_bank_transaction_rules!(tenant: context.tenant.id, authorize?: false) do
        Banking.update_bank_transaction_rule!(rule, %{enabled: false},
          tenant: context.tenant.id,
          authorize?: false
        )
      end

      # Categorized by hand, before any rule knows it.
      {:ok, by_hand} =
        Banking.categorize_bank_transaction(
          create_bank_txn!(context, "2.00", "EUR", "deposit"),
          %{
            transaction_type: "deposit",
            revenue_account_id: account_by_slot!(context.tenant, "revenue").id
          },
          tenant: context.tenant.id,
          authorize?: false
        )

      assert %{recognized: 0} = QontoAutomation.run(tenant(context))

      for txn <- [older, invoiced, disabled, by_hand],
          do: assert(status(context, txn) == :pending)

      assert %{recognized: 1} = QontoAutomation.run(tenant(context), existing: true)
      assert status(context, older) == :posted
    end

    test "posts for a company that never used the API", context do
      automate!(context, ["post_expenses"])
      txn = known_expense!(context, "-24.00")

      Repo.with_tenant(context.tenant.id, fn ->
        Repo.delete_all(from(c in Backfill.Resources.TenantConnection))
      end)

      assert %{expenses: 1} = QontoAutomation.run(tenant(context))
      assert status(context, txn) == :posted
    end

    test "never posts again what someone unposted", context do
      automate!(context, ["post_expenses"])
      txn = known_expense!(context, "-24.00")
      assert %{expenses: 1} = QontoAutomation.run(tenant(context))

      {:ok, _} =
        BankTransactionMutationService.unpost(reload(context, txn), context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      assert %{expenses: 0} = QontoAutomation.run(tenant(context))
      assert status(context, txn) == :pending
    end

    test "leaves every doubtful document to a person", context do
      automate!(context, ["approve_documents"])

      for overrides <- [
            %{"total_amount" => 121.0},
            %{"vendor_name" => "Inconnu"},
            %{"invoice_date" => "2025-12-01"},
            %{"tax_amount" => 5.0, "tax_breakdown" => []},
            %{"currency" => "USD"},
            # A foreign tax, a parity that betrays a misread currency, an absurd rate, an unknown
            # currency, and no word on VAT.
            %{"currency" => "USD", "total_amount" => 138.0, "subtotal" => 118.0},
            foreign("USD", 120.0),
            foreign("USD", 12.0),
            foreign("JPY", 138.0),
            Map.drop(foreign("USD", 138.0), ["subtotal"]),
            Map.put(foreign("USD", 138.0), "invoice_date", "2025-12-01"),
            %{"document_type" => "quote"}
          ] do
        txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
        qonto_document_task!(context.tenant, Map.merge(taxed_invoice(), overrides), txn)
        assert {overrides, QontoAutomation.run(tenant(context)).documents} == {overrides, 0}
      end
    end

    test "books a foreign invoice at the euros debited, then posts its payment", context do
      automate!(context, ["approve_documents", "post_expenses"])
      txn = create_bank_txn!(context, "-18.40", "EUR", "expense")

      extracted =
        Map.put(foreign("USD", 20.0), "tax_breakdown", [
          %{"rate" => 0, "taxable_amount" => 15.0, "tax_amount" => 0.0},
          %{"rate" => 0, "taxable_amount" => 5.0, "tax_amount" => 0.0}
        ])

      qonto_document_task!(context.tenant, invoice(extracted), txn)

      assert QontoAutomation.preview(tenant(context)).documents == 1
      assert QontoAutomation.run(tenant(context)) == %{documents: 1, expenses: 1, recognized: 0}
      assert status(context, txn) == :posted

      assert [{"EUR", total, [line]}] = bills_of(context, "18.40")
      assert Decimal.equal?(total, "18.40")
      assert Decimal.equal?(line["amount"], "18.40")
      assert line["description"] =~ "(20.00 USD)"
    end

    test "a foreign invoice joins the expense already posted for its payment", context do
      automate!(context, ["approve_documents", "post_expenses"])
      txn = known_expense!(context, "-18.40")
      assert %{expenses: 1} = QontoAutomation.run(tenant(context))

      qonto_document_task!(context.tenant, invoice(foreign("USD", 20.0)), txn)
      assert %{documents: 1} = QontoAutomation.run(tenant(context))
      assert bills_of(context, "18.40") == []
      assert count_records(context.tenant.id, Expense) == 1
    end

    test "a document without readable VAT joins only an expense already posted", context do
      automate!(context, ["approve_documents"])
      no_vat = Map.drop(foreign("EUR", 24.0), ["subtotal", "tax_amount"])

      pending = known_expense!(context, "-24.00")
      qonto_document_task!(context.tenant, invoice(no_vat), pending)
      assert %{documents: 0} = QontoAutomation.run(tenant(context))

      automate!(context, ["approve_documents", "post_expenses"])
      assert %{documents: 0, expenses: 1} = QontoAutomation.run(tenant(context), existing: true)
      expense_entries = count_records(context.tenant.id, JournalEntry)

      # VAT that was read but does not add up still needs a person.
      odd_vat = Map.merge(no_vat, %{"subtotal" => 30.0, "tax_amount" => 5.0})
      {odd, _upload} = qonto_document_task!(context.tenant, invoice(odd_vat), pending)

      assert %{documents: 1} = QontoAutomation.run(tenant(context))
      assert Inbox.get_task!(odd.id, tenant: context.tenant.id).status == :open
      assert status(context, pending) == :posted
      assert bills_of(context, "24.00") == []
      assert count_records(context.tenant.id, Expense) == 1
      assert count_records(context.tenant.id, JournalEntry) == expense_entries
    end

    test "a purchase already billed in its currency gets no second bill in euros", context do
      other = create_bank_txn!(context, "-99.00", "EUR", "expense")
      {_task, first} = qonto_document_task!(context.tenant, invoice(foreign("USD", 20.0)), other)
      assert {:ok, %{merged: false}} = api_approve(context, first)

      automate!(context, ["approve_documents"])
      txn = create_bank_txn!(context, "-18.40", "EUR", "expense")
      qonto_document_task!(context.tenant, invoice(foreign("USD", 20.0)), txn)
      assert %{documents: 0} = QontoAutomation.run(tenant(context))
      assert bills_of(context, "18.40") == []
    end

    test "a new vendor's invoice takes the account of its transaction", context do
      automate!(context, ["approve_documents"])
      travel = account!(context, "6251")

      {:ok, txn} =
        context
        |> create_bank_txn!("-120.00", "EUR", "expense")
        |> Banking.categorize_bank_transaction(%{expense_account_id: travel.id},
          tenant: context.tenant.id,
          authorize?: false
        )

      new_vendor = %{"vendor_name" => "Hôtel Léna", "invoice_number" => nil}
      qonto_document_task!(context.tenant, Map.merge(taxed_invoice(), new_vendor), txn)

      assert QontoAutomation.run(tenant(context)).documents == 1

      assert billed_accounts(context, 120) == [travel.id]
    end

    test "the bill replacing a posted expense keeps its account, not the vendor's", context do
      automate!(context, ["approve_documents"])
      gifts = account!(context, "6234")

      create_and_post_bill!(context, context.vendor, "13.00", "invoice", [
        {"13.00", context.expense_account.id}
      ])

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")

      {:ok, _posted} =
        BankTransactionMutationService.categorize_and_post(
          txn,
          %{"transaction_type" => "expense", "expense_account_id" => gifts.id},
          context.tenant,
          actor: context.ui_actor,
          surface: :ui
        )

      qonto_document_task!(context.tenant, taxed_invoice(), txn)
      assert QontoAutomation.run(tenant(context)).documents == 1
      assert billed_accounts(context, 120) == [gifts.id]
      assert status(context, txn) == :posted
    end

    test "a bill split over several accounts does not set the vendor's account", context do
      automate!(context, ["approve_documents"])
      insurance = account!(context, "616")

      create_and_post_bill!(context, context.vendor, "13.00", "invoice", [
        {"3.00", insurance.id},
        {"10.00", context.expense_account.id}
      ])

      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      qonto_document_task!(context.tenant, taxed_invoice(), txn)

      assert QontoAutomation.run(tenant(context)).documents == 1
      assert billed_accounts(context, 120) == [context.expense_account.id]
    end

    test "takes the transactions already here only when asked", context do
      old = known_expense!(context, "-24.00")
      automate!(context, ["post_expenses"])

      assert %{expenses: 0} = QontoAutomation.run(tenant(context))
      assert %{expenses: 1} = QontoAutomation.run(tenant(context), existing: true)
      assert status(context, old) == :posted
    end

    test "says why a document waits", context do
      txn = create_bank_txn!(context, "-99.00", "EUR", "expense")
      qonto_document_task!(context.tenant, taxed_invoice(), txn)
      assert QontoAutomation.preview(tenant(context)).documents_left == [amount: 1]
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "a bill posted, approved then paid keeps its single journal entry", context do
      bill = post_draft_bill!(context)
      assert [%{status: :posted} = entry] = entries(context, bill.id)

      automate!(context, ["approve_documents", "post_expenses"])

      assert QontoAutomation.run(tenant(context), existing: true) == %{
               documents: 0,
               expenses: 1,
               recognized: 0
             }

      drain_policies()

      assert [%{id: id, status: :posted}] = entries(context, bill.id)
      assert id == entry.id

      assert [payment] = TenantRecords.all(context.tenant.id, from(p in BillPayment))
      assert [%{status: :posted}] = entries(context, payment.id)
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "paying a bill approved under review posts the entry left in draft", context do
      automate!(context, ["approve_documents"])
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      qonto_document_task!(context.tenant, taxed_invoice(), txn)
      assert QontoAutomation.run(tenant(context)) == %{documents: 1, expenses: 0, recognized: 0}

      set_approval_settings(context.tenant.id, %{"vendor_bill" => true})
      drain_policies()
      bill_id = reload(context, txn).metadata["matched_vendor_bill_id"]
      bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
      assert entries(context, bill.id) == []

      assert {:ok, _bill} = bill_action(context, bill, :submit)
      assert {:ok, _bill} = bill_action(context, bill, :approve)
      drain_policies()
      assert [%{status: :draft} = draft] = entries(context, bill.id)

      set_approval_settings(context.tenant.id, %{"vendor_bill" => false})
      automate!(context, ["approve_documents", "post_expenses"])

      assert QontoAutomation.run(tenant(context), existing: true) == %{
               documents: 0,
               expenses: 1,
               recognized: 0
             }

      drain_policies()

      entries = entries(context, bill.id)

      assert [%{reverses_entry_id: nil, memo: "Bill from OVH"}] =
               Enum.filter(entries, &(&1.status == :posted))

      assert [%{status: :superseded}] = Enum.filter(entries, &(&1.id == draft.id))
      assert length(entries) == 2

      assert [payment] = TenantRecords.all(context.tenant.id, from(p in BillPayment))
      assert [%{status: :posted, memo: memo}] = entries(context, payment.id)
      assert memo =~ ~r/ to OVH$/
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "a corrected amount still reverses and replaces the bill's entry", context do
      bill = post_draft_bill!(context)
      [original] = entries(context, bill.id)

      change_total!(context, bill, "90.00")
      drain_policies()

      entries = entries(context, bill.id)
      assert length(entries) == 3
      assert Enum.find(entries, &(&1.id == original.id)).status == :reversed
      assert [_reversal] = Enum.filter(entries, &(&1.reverses_entry_id == original.id))
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "voiding a bill whose entry was kept still reverses it", context do
      bill = post_draft_bill!(context)
      [original] = entries(context, bill.id)

      assert {:ok, _bill} = bill_action(context, bill, :post)
      drain_policies()
      assert [%{status: :posted}] = entries(context, bill.id)

      assert {:ok, _bill} = bill_action(context, bill, :void)
      drain_policies()

      assert [%{status: :reversed}, %{status: :posted, reverses_entry_id: reversed_id}] =
               Enum.sort_by(entries(context, bill.id), &(&1.reverses_entry_id != nil))

      assert reversed_id == original.id
    end

    @tag sandbox_isolation: "REPEATABLE READ"
    test "a bill version that runs after a newer one posts nothing", context do
      bill = post_draft_bill!(context)
      original = head_payload(context, bill)
      change_total!(context, bill, "90.00")
      update_bill!(context, bill, original)

      versions =
        TenantRecords.all(
          context.tenant.id,
          from(v in CanonicalVersion,
            where: v.document_id == ^bill.id,
            order_by: [desc: v.version_sequence]
          )
        )

      for version <- versions do
        assert :ok =
                 perform_job(RunPoliciesWorker, %{
                   version_id: version.id,
                   tenant_id: context.tenant.id,
                   mutation_id: version.mutation_id
                 })
      end

      assert [%{status: :posted}] = entries(context, bill.id)
    end

    test "its identity cannot approve once the switch is off", context do
      txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
      {_task, upload} = qonto_document_task!(context.tenant, taxed_invoice(), txn)

      assert {:error, :forbidden} =
               Approval.approve(
                 context.tenant,
                 upload,
                 Actor.for_automation(context.tenant),
                 api_request(context.client, "off")
               )
    end
  end

  defp post_draft_bill!(context) do
    automate!(context, ["approve_documents"])
    txn = create_bank_txn!(context, "-120.00", "EUR", "expense")
    qonto_document_task!(context.tenant, taxed_invoice(), txn)
    assert QontoAutomation.run(tenant(context)) == %{documents: 1, expenses: 0, recognized: 0}
    drain_policies()

    bill_id = reload(context, txn).metadata["matched_vendor_bill_id"]
    Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)
  end

  defp drain_policies,
    do: assert(%{failure: 0} = Oban.drain_queue(queue: :policy_dispatch, with_safety: false))

  defp entries(context, document_id) do
    TenantRecords.all(
      context.tenant.id,
      from(e in JournalEntry, where: e.canonical_document_id == ^document_id)
    )
  end

  defp debits(context, entry), do: amounts(context, entry, :debit_amount)
  defp credits(context, entry), do: amounts(context, entry, :credit_amount)

  defp amounts(context, entry, side) do
    for line <-
          TenantRecords.all(
            context.tenant.id,
            from(l in JournalEntryLine, where: l.journal_entry_id == ^entry.id)
          ),
        amount = Map.fetch!(line, side),
        into: %{},
        do: {line.account_id, amount |> Decimal.round(2) |> Decimal.to_string()}
  end

  defp bill_action(context, bill, action, payload \\ nil) do
    current = Procurement.get_canonical_vendor_bill!(bill.id, tenant: context.tenant.id)
    key = "test-#{action}-#{System.unique_integer([:positive])}"

    VendorBillWorkflow.process(context.tenant, payload || current,
      actor: context.ui_actor,
      actor_provenance: [
        surface: :ui,
        action: action,
        target_document_id: bill.id,
        idempotency_key: key,
        idempotency_scope: "vendor_bill:ui:lifecycle",
        executor_id: "test/bill"
      ],
      quarantine?: false,
      reactor_async?: false,
      workflow_tracking?: false
    )
  end

  defp change_total!(context, bill, total) do
    update_bill!(
      context,
      bill,
      Map.merge(head_payload(context, bill), %{
        "total_amount" => total,
        "subtotal" => total,
        "tax_amount" => "0.00",
        "amount_remaining" => total,
        "lines" => [
          %{
            "line_key" => "line-1",
            "description" => "OVH",
            "amount" => total,
            "account_id" => context.expense_account.id
          }
        ]
      })
    )
  end

  defp update_bill!(context, bill, payload) do
    identity = %{
      "bill_id" => bill.source_id,
      "source_id" => bill.source_id,
      "source_system" => bill.source_system,
      "connection_id" => bill.connection_id
    }

    assert {:ok, _result} = bill_action(context, bill, :update, Map.merge(payload, identity))
  end

  defp head_payload(context, bill) do
    [head] =
      TenantRecords.all(
        context.tenant.id,
        from(v in CanonicalVersion, where: v.document_id == ^bill.id and v.latest)
      )

    head.payload
  end

  defp billed_accounts(context, total) do
    TenantRecords.all(
      context.tenant.id,
      from(v in CanonicalVersion,
        join: b in VendorBill,
        on: b.id == v.document_id,
        where: v.latest == true and b.total_amount == ^total,
        select: fragment("?->'lines'->0->>'account_id'", v.payload)
      )
    )
  end

  defp taxed_invoice do
    invoice(%{
      "total_amount" => 120.0,
      "subtotal" => 100.0,
      "tax_amount" => 20.0,
      "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
    })
  end

  # Without VAT, as foreign suppliers bill.
  defp foreign(currency, total) do
    %{
      "currency" => currency,
      "total_amount" => total,
      "subtotal" => total,
      "tax_amount" => 0.0,
      "tax_breakdown" => []
    }
  end

  defp bills_of(context, total) do
    TenantRecords.all(
      context.tenant.id,
      from(v in CanonicalVersion,
        join: b in VendorBill,
        on: b.id == v.document_id,
        where: v.latest == true and b.total_amount == ^Decimal.new(total),
        select: {b.currency, b.total_amount, fragment("?->'lines'", v.payload)}
      )
    )
  end

  defp account!(context, code) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: context.tenant.id,
        source_system: "manual",
        source_id: "account-#{code}",
        code: code,
        name: code,
        type: "expense",
        active: true
      },
      tenant: context.tenant.id,
      authorize?: false
    )
  end

  defp automate!(context, switches) do
    settings = QontoAutomation.from_form(Map.new(switches, &{&1, "true"}), tenant(context))

    {:ok, _tenant} =
      Tenants.update_tenant(context.tenant, %{automation_settings: settings},
        actor: context.ui_actor
      )
  end

  # Money in: a sale from 1000, a refund from 10 to 100, nothing under 10. Money out: a transfer.
  defp rules!(context) do
    revenue = account_by_slot!(context.tenant, "revenue")

    savings =
      Ledger.create_canonical_account!(
        %{
          tenant_id: context.tenant.id,
          source_system: "manual",
          source_id: "savings",
          code: "508",
          name: "Placements",
          type: "asset"
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    for rule <- [
          %{
            transaction_type: "deposit",
            revenue_account_id: revenue.id,
            min_amount: Decimal.new(1000)
          },
          %{
            transaction_type: "refund",
            expense_account_id: context.expense_account.id,
            min_amount: Decimal.new(10),
            max_amount: Decimal.new(100)
          },
          %{transaction_type: "transfer_out", transfer_account_id: savings.id}
        ] do
      %{tenant_id: context.tenant.id, name: rule.transaction_type, merchant_pattern: "OVH"}
      |> Map.merge(rule)
      |> Banking.create_bank_transaction_rule!(tenant: context.tenant.id, authorize?: false)
    end
  end

  defp known_expense!(context, amount) do
    {:ok, txn} =
      context
      |> create_bank_txn!(amount, "EUR", "expense")
      |> Banking.categorize_bank_transaction(
        %{transaction_type: "expense", expense_account_id: context.expense_account.id},
        tenant: context.tenant.id,
        authorize?: false
      )

    txn
  end

  defp tenant(context), do: Tenants.get_tenant!(context.tenant.id)
  defp status(context, txn), do: reload(context, txn).status

  defp reload(context, txn),
    do: Banking.get_bank_transaction!(txn.id, tenant: context.tenant.id, authorize?: false)

  defp create_bank_txn!(context, amount, currency, type) do
    {:ok, txn} =
      Banking.ingest_bank_transaction(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: context.bank_account.id,
          canonical: %{
            "source_system" => "qonto",
            "source_id" => "qonto-txn-#{System.unique_integer([:positive])}",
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
        actor: context.ui_actor,
        surface: :ui
      )

    result
  end

  defp mark_reconciled!(tenant_id, txn_id) do
    Repo.with_tenant(tenant_id, fn ->
      Repo.query!(
        "SELECT set_config('app.bank_transaction_mutation_projection', $1, true)",
        [txn_id]
      )

      Repo.query!(
        "UPDATE finance_bank_transactions SET status = 'reconciled', reconciled_at = NOW() WHERE id = $1",
        [Ecto.UUID.dump!(txn_id)]
      )

      Repo.query!("SELECT set_config('app.bank_transaction_mutation_projection', '', true)", [])
    end)
  end

  defp create_vendor!(context, name) do
    {:ok, vendor} =
      Ledger.create_canonical_vendor(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "vendor-#{System.unique_integer([:positive])}",
            "name" => name
          }
        },
        tenant: context.tenant.id,
        actor: context.ui_actor
      )

    vendor
  end

  defp create_and_post_bill!(context, vendor, total, proof, lines \\ nil) do
    lines = lines || [{total, context.expense_account.id}]

    extracted =
      if proof == "receipt" do
        %{
          "document_type" => "receipt",
          "merchant_name" => vendor.name,
          "receipt_date" => "2026-12-01",
          "currency" => "EUR",
          "receipt_total" => total
        }
      else
        invoice(%{"total_amount" => total, "vendor_name" => vendor.name})
      end

    {task, _upload} = document_task!(context.tenant, extracted)

    {:ok, %{document_id: bill_id}} =
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :vendor_bill,
        %{
          "vendor_id" => vendor.id,
          "vendor_name" => vendor.name,
          "currency" => "EUR",
          "total_amount" => total,
          "bill_date" => "2026-12-01",
          "metadata" => %{"proof" => proof},
          "lines" =>
            for {{amount, account_id}, index} <- Enum.with_index(lines, 1) do
              %{
                "line_key" => "line-#{index}",
                "description" => "OVH",
                "amount" => amount,
                "account_id" => account_id
              }
            end
        },
        context.ui_actor,
        %{
          request_id: "bill-setup-#{System.unique_integer([:positive])}",
          session_digest: String.duplicate("c", 64)
        }
      )

    bill = Procurement.get_canonical_vendor_bill!(bill_id, tenant: context.tenant.id)

    {:ok, approved} =
      VendorBillWorkflow.process(
        context.tenant,
        bill,
        actor: context.ui_actor,
        actor_provenance: [
          surface: :ui,
          action: :post,
          target_document_id: bill.id,
          idempotency_key: "setup-post-#{bill.id}",
          idempotency_scope: "vendor_bill:ui:lifecycle",
          executor_id: "test/setup"
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )

    approved
  end

  defp set_vat(tenant_id, settings) do
    Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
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
