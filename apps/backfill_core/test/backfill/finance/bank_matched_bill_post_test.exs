# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.BankMatchedBillPostTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.DocumentReviewFixtures
  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.{Banking, Procurement}
  alias Backfill.Finance.{BankTransactionMutationService, BankTransactionPostingService}
  alias Backfill.Inbound.Finance.VendorBillWorkflow
  alias Backfill.Inbox.DocumentApproval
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
