# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceConformanceTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Canonical.Expense, as: CanonicalExpense
  alias Backfill.Domains.{Ledger, Platform}

  alias Backfill.Inbound.Finance.{
    BankTransferWorkflow,
    BillPaymentWorkflow,
    CreditMemoWorkflow,
    DepositWorkflow,
    ExpenseWorkflow,
    InvoiceWorkflow,
    PaymentWorkflow,
    RefundReceiptWorkflow,
    SalesReceiptWorkflow,
    VendorBillWorkflow,
    VendorCreditWorkflow
  }

  alias Backfill.Provenance.{
    BillPaymentApplication,
    GlMutationRegistry,
    MutationContext,
    MutationEventContext,
    ResourcePropagation,
    ResourceWriter
  }

  alias Backfill.Provenance.Specs.BankTransfer, as: BankTransferSpec
  alias Backfill.Provenance.Specs.BillPayment, as: BillPaymentSpec
  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Provenance.Specs.Deposit, as: DepositSpec
  alias Backfill.Provenance.Specs.Expense, as: ExpenseSpec
  alias Backfill.Provenance.Specs.Invoice, as: InvoiceSpec
  alias Backfill.Provenance.Specs.Payment, as: PaymentSpec
  alias Backfill.Provenance.Specs.RefundReceipt, as: RefundReceiptSpec
  alias Backfill.Provenance.Specs.SalesReceipt, as: SalesReceiptSpec
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Provenance.Specs.VendorCredit, as: VendorCreditSpec
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Account, JournalEntry, JournalEntryLine}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Testing.Provenance.ContractSpec
  alias Backfill.Testing.Provenance.ResourceConformance
  alias Backfill.Workers.RunPoliciesWorker

  @accepted_at ~U[2026-07-28 08:09:10.123456Z]

  @vendor_bill_cases if GlMutationRegistry.registered_spec?(VendorBillSpec),
                       do: [vendor_bill: VendorBillSpec],
                       else: []
  @vendor_credit_cases if GlMutationRegistry.registered_spec?(VendorCreditSpec),
                         do: [vendor_credit: VendorCreditSpec],
                         else: []
  @bill_payment_cases if GlMutationRegistry.registered_spec?(BillPaymentSpec),
                        do: [bill_payment: BillPaymentSpec],
                        else: []
  @deposit_cases if GlMutationRegistry.registered_spec?(DepositSpec),
                   do: [deposit: DepositSpec],
                   else: []
  @bank_transfer_cases if GlMutationRegistry.registered_spec?(BankTransferSpec),
                         do: [bank_transfer: BankTransferSpec],
                         else: []

  @resource_cases [
                    expense: ExpenseSpec,
                    invoice: InvoiceSpec,
                    payment: PaymentSpec,
                    credit_memo: CreditMemoSpec,
                    sales_receipt: SalesReceiptSpec,
                    refund_receipt: RefundReceiptSpec
                  ] ++
                    @vendor_bill_cases ++
                    @vendor_credit_cases ++
                    @bill_payment_cases ++ @deposit_cases ++ @bank_transfer_cases

  @vendor_bill_resources if @vendor_bill_cases == [], do: [], else: [:vendor_bill]
  @vendor_credit_resources if @vendor_credit_cases == [], do: [], else: [:vendor_credit]
  @bill_payment_resources if @bill_payment_cases == [], do: [], else: [:bill_payment]
  @deposit_resources if @deposit_cases == [], do: [], else: [:deposit]
  @bank_transfer_resources if @bank_transfer_cases == [], do: [], else: [:bank_transfer]

  @actor_ingress_resources [
                             :expense,
                             :invoice,
                             :payment,
                             :credit_memo,
                             :sales_receipt,
                             :refund_receipt
                           ] ++
                             @vendor_bill_resources ++
                             @vendor_credit_resources ++
                             @bill_payment_resources ++
                             @deposit_resources ++ @bank_transfer_resources
  @dependency_resources [
                          :expense,
                          :payment,
                          :credit_memo,
                          :sales_receipt,
                          :refund_receipt
                        ] ++
                          @vendor_bill_resources ++
                          @vendor_credit_resources ++
                          @bill_payment_resources ++
                          @deposit_resources ++ @bank_transfer_resources
  @tombstone_resources [
                         :expense,
                         :invoice,
                         :payment,
                         :credit_memo,
                         :sales_receipt,
                         :refund_receipt
                       ] ++
                         @vendor_bill_resources ++
                         @vendor_credit_resources ++
                         @bill_payment_resources ++
                         @deposit_resources ++ @bank_transfer_resources

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    connection =
      Platform.create_connection!(
        %{
          connector: "test",
          connection_id: "resource-conformance-#{System.unique_integer([:positive])}",
          label: "Resource Conformance",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "conformance-revenue-#{System.unique_integer([:positive])}",
          name: "Conformance Revenue Without Code",
          type: "revenue",
          sub_type: "sales",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    deposit_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "conformance-cash-#{System.unique_integer([:positive])}",
          name: "Conformance Cash Without Code",
          type: "asset",
          sub_type: "cash",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    expense_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "conformance-expense-#{System.unique_integer([:positive])}",
          name: "Conformance Expense Without Code",
          type: "expense",
          sub_type: "operating_expense",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    transfer_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "conformance-transfer-#{System.unique_integer([:positive])}",
          name: "Conformance Transfer Account Without Code",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    vendor =
      Ledger.create_canonical_vendor!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "conformance-vendor-#{System.unique_integer([:positive])}",
          name: "Conformance Vendor",
          currency: "USD"
        },
        tenant: tenant.id,
        authorize?: false
      )

    Repo.with_tenant(tenant.id, fn ->
      ids = [account.id, deposit_account.id, expense_account.id, transfer_account.id]
      assert {4, _} = Repo.update_all(where(Account, [a], a.id in ^ids), set: [code: nil])
    end)

    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, tenant_user)

    %{
      account: account,
      actor: actor,
      connection: connection,
      deposit_account: deposit_account,
      expense_account: expense_account,
      tenant: tenant,
      transfer_account: transfer_account,
      user: user,
      vendor: vendor
    }
  end

  for {resource, spec} <- @resource_cases do
    test "#{resource} satisfies the registered codec, adapter, spec, and writer contract" do
      ResourceConformance.assert_registered_contract!(unquote(spec))
    end
  end

  for {resource, _spec} <- @resource_cases do
    test "#{resource} satisfies retry, recurrence, exact-base, evidence, and effect invariants",
         context do
      resource = unquote(resource)
      spec = spec(resource)
      mutation_context = mutation_context(context.tenant.id, resource, "history")
      a = payload(resource, context)

      event1 = event(spec, mutation_context, 1, "create")
      first = run!(resource, context.tenant, a, mutation_context, event1)
      retry = run!(resource, context.tenant, a, mutation_context, event1)

      version1 =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

      equal =
        run!(
          resource,
          context.tenant,
          a,
          mutation_context,
          event(spec, mutation_context, 2, "equal", version1)
        )

      b = change_amount(resource, a, "125.00")

      changed =
        run!(
          resource,
          context.tenant,
          b,
          mutation_context,
          event(spec, mutation_context, 3, "changed", version1)
        )

      version2 =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, changed.document_version_id)

      restored =
        run!(
          resource,
          context.tenant,
          a,
          mutation_context,
          event(spec, mutation_context, 4, "restored", version2)
        )

      stale_result =
        run(
          resource,
          context.tenant,
          change_amount(resource, a, "150.00"),
          mutation_context,
          event(spec, mutation_context, 5, "stale", version1)
        )

      policy_jobs =
        all_enqueued(worker: RunPoliciesWorker)
        |> Enum.filter(&(&1.args["tenant_id"] == context.tenant.id))

      ResourceConformance.assert_occurrence_history!(%{
        spec: spec,
        tenant_id: context.tenant.id,
        first: first,
        retry: retry,
        equal: equal,
        changed: changed,
        restored: restored,
        stale_result: stale_result,
        policy_jobs: policy_jobs
      })
    end

    test "#{resource} rejects forged tenant and base authority atomically", context do
      resource = unquote(resource)
      spec = spec(resource)
      before = ResourceConformance.snapshot(spec, context.tenant.id)
      other_tenant = TenantsFixtures.tenant_fixture()
      wrong_tenant_context = mutation_context(other_tenant.id, resource, "tenant-forgery")

      wrong_tenant_result =
        run(
          resource,
          context.tenant,
          payload(resource, context),
          wrong_tenant_context,
          event(spec, wrong_tenant_context, 1, "tenant-forgery")
        )

      ResourceConformance.assert_rolled_back!(
        before,
        spec,
        context.tenant.id,
        wrong_tenant_result
      )

      base_context = mutation_context(context.tenant.id, resource, "base-forgery")
      base_payload = payload(resource, context)

      created =
        run!(
          resource,
          context.tenant,
          base_payload,
          base_context,
          event(spec, base_context, 1, "create")
        )

      version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

      before_forged_base = ResourceConformance.snapshot(spec, context.tenant.id)

      forged_event =
        spec
        |> event(base_context, 2, "forged-base", version)
        |> Map.put(:expected_base_content_hash, String.duplicate("f", 64))

      forged_base_result =
        run(
          resource,
          context.tenant,
          change_amount(resource, base_payload, "175.00"),
          base_context,
          forged_event
        )

      ResourceConformance.assert_rolled_back!(
        before_forged_base,
        spec,
        context.tenant.id,
        forged_base_result
      )
    end

    if resource in @dependency_resources do
      test "#{resource} rejects forged dependency authority atomically", context do
        resource = unquote(resource)
        spec = spec(resource)
        dependency_context = mutation_context(context.tenant.id, resource, "dependency-forgery")
        before_dependency = ResourceConformance.snapshot(spec, context.tenant.id)

        dependency_result =
          run(
            resource,
            context.tenant,
            forged_dependency_payload(resource, context),
            dependency_context,
            event(spec, dependency_context, 1, "dependency-forgery")
          )

        ResourceConformance.assert_rolled_back!(
          before_dependency,
          spec,
          context.tenant.id,
          dependency_result
        )
      end
    end

    test "#{resource} rolls back document, version, mutation, policy, and group state", context do
      resource = unquote(resource)
      spec = spec(resource)
      mutation_context = mutation_context(context.tenant.id, resource, "policy-fault")
      before = ResourceConformance.snapshot(spec, context.tenant.id)

      result =
        run(
          resource,
          context.tenant,
          payload(resource, context),
          mutation_context,
          event(spec, mutation_context, 1, "policy-fault"),
          policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_policy_fault} end
        )

      ResourceConformance.assert_rolled_back!(before, spec, context.tenant.id, result)
    end

    test "#{resource} retries policy execution without duplicating its GL effect", context do
      resource = unquote(resource)
      spec = spec(resource)
      mutation_context = mutation_context(context.tenant.id, resource, "exactly-once")
      effect_payload = effect_payload(resource, context)
      event1 = event(spec, mutation_context, 1, "effect")
      first = run!(resource, context.tenant, effect_payload, mutation_context, event1)

      {effect, retry} =
        effect_result(
          resource,
          context.tenant,
          effect_payload,
          mutation_context,
          first,
          event1
        )

      assert retry.mutation_id == effect.mutation_id
      assert retry.document_version_id == effect.document_version_id

      ResourceConformance.assert_exactly_once_effect!(
        context.tenant.id,
        effect.document_version_id
      )
    end
  end

  for resource <- @actor_ingress_resources do
    test "#{resource} reversal offsets the posted amounts on the same account UUIDs", context do
      resource = unquote(resource)
      tenant_id = context.tenant.id
      spec = spec(resource)
      mutation = mutation_context(tenant_id, resource, "journal-reversal")
      payload = effect_payload(resource, context)

      first_event = event(spec, mutation, 1, "create")
      first = run!(resource, context.tenant, payload, mutation, first_event)

      {posted_result, _retry} =
        effect_result(resource, context.tenant, payload, mutation, first, first_event)

      version = TenantRecords.get!(tenant_id, CanonicalVersion, posted_result.document_version_id)
      ResourceConformance.assert_exactly_once_effect!(tenant_id, version.id)

      original =
        TenantRecords.one!(
          tenant_id,
          where(JournalEntry, canonical_document_version_id: ^version.id)
        )

      assert original.status == :posted

      voided =
        run!(
          resource,
          context.tenant,
          payload,
          mutation,
          event(
            spec,
            mutation,
            if(posted_result.document_version_id == first.document_version_id, do: 2, else: 3),
            "void",
            version
          ),
          semantic_action: :void
        )

      job = %Oban.Job{
        args: %{
          "tenant_id" => tenant_id,
          "version_id" => voided.document_version_id,
          "mutation_id" => voided.mutation_id
        }
      }

      assert :ok = RunPoliciesWorker.perform(job)
      assert :ok = RunPoliciesWorker.perform(job)
      assert TenantRecords.get!(tenant_id, JournalEntry, original.id).status == :reversed

      reversal =
        TenantRecords.one!(tenant_id, where(JournalEntry, reverses_entry_id: ^original.id))

      assert reversal.status == :posted

      posted =
        TenantRecords.all(tenant_id, where(JournalEntryLine, journal_entry_id: ^original.id))

      reversed =
        TenantRecords.all(tenant_id, where(JournalEntryLine, journal_entry_id: ^reversal.id))

      for field <- [:debit_amount, :credit_amount] do
        sum = Enum.reduce(posted, Decimal.new(0), &Decimal.add(Map.fetch!(&1, field) || 0, &2))
        assert Decimal.equal?(sum, Decimal.new("100.00"))
      end

      assert_original_posting(resource, posted, context)
      assert length(posted) >= 2
      assert Enum.all?(posted, & &1.account_id)

      assert Enum.sort(Enum.map(posted, &{&1.account_id, &1.debit_amount, &1.credit_amount})) ==
               Enum.sort(Enum.map(reversed, &{&1.account_id, &1.credit_amount, &1.debit_amount}))
    end
  end

  for resource <- @tombstone_resources do
    test "#{resource} retains a reciprocal tombstone and converges on retry", context do
      resource = unquote(resource)
      spec = spec(resource)
      mutation_context = mutation_context(context.tenant.id, resource, "tombstone")
      base_payload = tombstone_payload(resource, context)

      created =
        run!(
          resource,
          context.tenant,
          base_payload,
          mutation_context,
          event(spec, mutation_context, 1, "create")
        )

      base_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

      {semantic_action, operation} = tombstone_semantics(resource)
      tombstone_event = event(spec, mutation_context, 2, "tombstone", base_version)

      result =
        run!(
          resource,
          context.tenant,
          base_payload,
          mutation_context,
          tombstone_event,
          semantic_action: semantic_action
        )

      retry =
        run!(
          resource,
          context.tenant,
          base_payload,
          mutation_context,
          tombstone_event,
          semantic_action: semantic_action
        )

      ResourceConformance.assert_tombstone!(%{
        spec: spec,
        semantic_action: semantic_action,
        operation: operation,
        base_version: base_version,
        result: result,
        retry: retry
      })
    end
  end

  for resource <- @actor_ingress_resources do
    test "#{resource} actor ingress binds actor, release, target, and payload authority",
         context do
      resource = unquote(resource)
      spec = spec(resource)
      payload = payload(resource, context)
      command_key = "actor-ingress-#{resource}-#{System.unique_integer([:positive])}"

      assert {:ok, actor_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :create,
                 command_key,
                 executor_version: "release-a",
                 executor_digest: String.duplicate("a", 64),
                 accepted_at: @accepted_at
               )

      assert {:ok, actor_event} =
               ResourcePropagation.event_context(
                 resource,
                 actor_context,
                 payload,
                 "create"
               )

      first =
        run!(
          resource,
          context.tenant,
          payload,
          actor_context,
          actor_event,
          actor: context.actor,
          command_action: :create,
          finalize_mutation_group?: true
        )

      assert {:ok, retry_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :create,
                 command_key,
                 executor_version: "release-b",
                 executor_digest: String.duplicate("b", 64),
                 accepted_at: DateTime.add(@accepted_at, 60, :second)
               )

      assert retry_context.id == actor_context.id
      assert retry_context.executor_version == actor_context.executor_version
      assert retry_context.executor_digest == actor_context.executor_digest
      assert retry_context.accepted_at == actor_context.accepted_at

      assert {:ok, retry_event} =
               ResourcePropagation.event_context(resource, retry_context, payload, "create")

      retry =
        run!(
          resource,
          context.tenant,
          payload,
          retry_context,
          retry_event,
          actor: context.actor,
          command_action: :create,
          finalize_mutation_group?: true
        )

      assert retry.mutation_id == first.mutation_id
      assert retry.document_version_id == first.document_version_id

      forged_payload =
        payload(resource, context)
        |> Map.merge(%{
          "actor_id" => Ecto.UUID.generate(),
          "causation_mutation_id" => Ecto.UUID.generate(),
          "executor_id" => "payload-forged-executor",
          "mutation_group_id" => Ecto.UUID.generate(),
          "root_mutation_id" => Ecto.UUID.generate(),
          "tenant_id" => Ecto.UUID.generate()
        })

      assert {:ok, forged_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :create,
                 "forged-payload-#{System.unique_integer([:positive])}",
                 accepted_at: @accepted_at
               )

      assert {:ok, trusted_event} =
               ResourcePropagation.event_context(
                 resource,
                 forged_context,
                 forged_payload,
                 "forged-payload"
               )

      assert forged_context.tenant_id == context.tenant.id
      assert forged_context.actor_id == context.user.id
      assert trusted_event.causation_mutation_id == nil
      assert trusted_event.root_mutation_id == nil

      {other_user, other_tenant_user} =
        AccountsFixtures.add_user_to_tenant(context.tenant, role: :admin)

      other_actor = Actor.new(other_user, context.tenant, other_tenant_user)
      actor_forgery_payload = payload(resource, context)

      assert {:ok, actor_forgery_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :create,
                 "actor-forgery-#{System.unique_integer([:positive])}",
                 accepted_at: @accepted_at
               )

      assert {:ok, actor_forgery_event} =
               ResourcePropagation.event_context(
                 resource,
                 actor_forgery_context,
                 actor_forgery_payload,
                 "actor-forgery"
               )

      before_actor_forgery = ResourceConformance.snapshot(spec, context.tenant.id)

      actor_forgery_result =
        run(
          resource,
          context.tenant,
          actor_forgery_payload,
          actor_forgery_context,
          actor_forgery_event,
          actor: other_actor,
          command_action: :create,
          finalize_mutation_group?: true
        )

      ResourceConformance.assert_rolled_back!(
        before_actor_forgery,
        spec,
        context.tenant.id,
        actor_forgery_result
      )

      other_payload = payload(resource, context)

      assert {:ok, other_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :create,
                 "other-target-#{System.unique_integer([:positive])}",
                 accepted_at: @accepted_at
               )

      assert {:ok, other_event} =
               ResourcePropagation.event_context(resource, other_context, other_payload, "create")

      other =
        run!(
          resource,
          context.tenant,
          other_payload,
          other_context,
          other_event,
          actor: context.actor,
          command_action: :create,
          finalize_mutation_group?: true
        )

      assert {:ok, update_context} =
               ResourcePropagation.actor_context(
                 resource,
                 context.actor,
                 :api,
                 :update,
                 "target-forgery-#{System.unique_integer([:positive])}",
                 accepted_at: @accepted_at
               )

      before_target_forgery = ResourceConformance.snapshot(spec, context.tenant.id)

      assert {:error, :resource_update_target_mismatch} =
               ResourcePropagation.event_context(
                 resource,
                 update_context,
                 change_amount(resource, payload, "175.00"),
                 "target-forgery",
                 target_document_id: other.document_id
               )

      assert ResourceConformance.snapshot(spec, context.tenant.id) == before_target_forgery
    end
  end

  test "the shared writer rolls back every test seam after its corresponding fault stage",
       context do
    assert :ok = GlMutationRegistry.initialize_provenance_cache!()

    for stage <- [:document, :version, :lines, :policy] do
      source_id = "contract-fault-#{stage}-#{System.unique_integer([:positive])}"
      mutation_context = contract_context(context.tenant.id, stage)
      {canonical, payload} = contract_payload(context.connection.id, source_id)
      before = ResourceConformance.snapshot(ContractSpec, context.tenant.id)

      result =
        ResourceWriter.persist(
          ContractSpec,
          context.tenant,
          canonical,
          payload,
          mutation_context,
          contract_event(mutation_context, source_id),
          conformance_fault: stage,
          finalize_group?: true
        )

      ResourceConformance.assert_rolled_back!(
        before,
        ContractSpec,
        context.tenant.id,
        result
      )
    end
  end

  defp spec(:expense), do: ExpenseSpec
  defp spec(:invoice), do: InvoiceSpec
  defp spec(:payment), do: PaymentSpec

  if @deposit_cases != [] do
    defp spec(:deposit), do: DepositSpec
  end

  if @bill_payment_cases != [] do
    defp spec(:bill_payment), do: BillPaymentSpec
  end

  if @bank_transfer_cases != [] do
    defp spec(:bank_transfer), do: BankTransferSpec
  end

  defp spec(:credit_memo), do: CreditMemoSpec
  defp spec(:sales_receipt), do: SalesReceiptSpec
  defp spec(:refund_receipt), do: RefundReceiptSpec

  if @vendor_bill_cases != [] do
    defp spec(:vendor_bill), do: VendorBillSpec
  end

  if @vendor_credit_cases != [] do
    defp spec(:vendor_credit), do: VendorCreditSpec
  end

  defp mutation_context(tenant_id, resource, suffix) do
    MutationContext.for_system(tenant_id,
      executor_id: "#{resource}-conformance",
      executor_version: "v1",
      executor_digest: String.duplicate("c", 64),
      idempotency_scope: "#{resource}-conformance:#{suffix}",
      idempotency_key: Ecto.UUID.generate(),
      accepted_at: @accepted_at
    )
  end

  defp event(spec, context, ordinal, key, base \\ nil) do
    opts = [
      accepted_at: context.accepted_at,
      event_idempotency_scope: "#{context.idempotency_scope}:#{spec.event_scope()}",
      event_idempotency_key: key,
      group_ordinal: ordinal
    ]

    opts =
      if base do
        Keyword.merge(opts,
          expected_base_version_id: base.id,
          expected_base_content_hash: spec.codec().content_hash(base)
        )
      else
        opts
      end

    MutationEventContext.new!(context, opts)
  end

  defp run!(resource, tenant, payload, context, event, opts \\ []) do
    assert {:ok, result} = run(resource, tenant, payload, context, event, opts)
    result
  end

  defp run(resource, tenant, payload, context, event, opts \\ []) do
    opts =
      Keyword.merge(
        [
          mutation_context: context,
          mutation_event: event,
          finalize_mutation_group?: false,
          quarantine?: false
        ],
        opts
      )

    execute_workflow(
      resource,
      tenant,
      payload,
      resource_run_options(resource, payload, context, event, opts)
    )
  end

  defp resource_run_options(:bill_payment, payload, context, event, opts) do
    root_action = if event.expected_base_version_id, do: :update, else: :create

    action =
      Keyword.get(opts, :semantic_action) ||
        Keyword.get(opts, :command_action) || root_action

    companion = BillPaymentApplication.new(context, action, root_action, payload, opts)

    Keyword.merge(opts,
      atomic_companion: companion,
      atomic_companion_evidence: companion.source_evidence,
      command_action: root_action
    )
  end

  defp resource_run_options(_resource, _payload, _context, _event, opts), do: opts

  defp execute_workflow(:expense, tenant, payload, opts),
    do: ExpenseWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:invoice, tenant, payload, opts),
    do: InvoiceWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:payment, tenant, payload, opts),
    do: PaymentWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:bill_payment, tenant, payload, opts),
    do: BillPaymentWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:bank_transfer, tenant, payload, opts),
    do: BankTransferWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:credit_memo, tenant, payload, opts),
    do: CreditMemoWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:deposit, tenant, payload, opts),
    do: DepositWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:sales_receipt, tenant, payload, opts),
    do: SalesReceiptWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:refund_receipt, tenant, payload, opts),
    do: RefundReceiptWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:vendor_bill, tenant, payload, opts),
    do: VendorBillWorkflow.process(tenant, payload, opts)

  defp execute_workflow(:vendor_credit, tenant, payload, opts),
    do: VendorCreditWorkflow.process(tenant, payload, opts)

  defp payload(:expense, context) do
    source_id = "expense-conformance-#{System.unique_integer([:positive])}"

    %{
      "expense_id" => source_id,
      "source_id" => source_id,
      "source_system" => "test",
      "connection_id" => context.connection.id,
      "amount" => "100.00",
      "currency" => "USD",
      "expense_date" => "2026-07-28",
      "vendor_name" => "Conformance Vendor",
      "description" => "Shared conformance expense",
      "status" => "approved"
    }
  end

  defp payload(:invoice, context) do
    source_id = "invoice-conformance-#{System.unique_integer([:positive])}"

    %{
      "invoice_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => context.connection.id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-28",
      "status" => "draft",
      "lines" => [
        %{
          "line_key" => "provider-line-1",
          "line_ref" => "provider-line-1",
          "amount" => "100.00",
          "description" => "Shared conformance invoice"
        }
      ]
    }
  end

  defp payload(:payment, context) do
    source_id = "payment-conformance-#{System.unique_integer([:positive])}"

    %{
      "payment_id" => source_id,
      "source_id" => source_id,
      "source_system" => "test",
      "connection_id" => context.connection.id,
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "pending",
      "payment_method" => "card",
      "metadata" => %{}
    }
  end

  if @deposit_cases != [] do
    defp payload(:deposit, context) do
      source_id = "deposit-conformance-#{System.unique_integer([:positive])}"

      %{
        "deposit_id" => source_id,
        "source_id" => source_id,
        "source_system" => "test",
        "connection_id" => context.connection.id,
        "document_number" => "DEP-CONFORMANCE",
        "status" => "pending",
        "currency" => "USD",
        "total_amount" => "100.00",
        "deposit_date" => "2026-07-28",
        "deposit_to_account_id" => context.deposit_account.id,
        "dimensions" => %{},
        "metadata" => %{"business_reference" => "shared-conformance"},
        "lines" => [
          %{
            "line_key" => "provider-deposit-line-1",
            "line_ref" => "provider-deposit-line-1",
            "source_document_type" => "other",
            "amount" => "100.00",
            "currency" => "USD",
            "account_id" => context.account.id,
            "account_code" => nil,
            "description" => "Shared conformance deposit",
            "dimensions" => %{},
            "metadata" => %{}
          }
        ]
      }
    end
  end

  defp payload(:bill_payment, context) do
    source_id = "bill-payment-conformance-#{System.unique_integer([:positive])}"

    %{
      "payment_id" => source_id,
      "source_id" => source_id,
      "source_system" => "test",
      "connection_id" => context.connection.id,
      "vendor_id" => context.vendor.id,
      "amount" => "100.00",
      "currency" => "USD",
      "payment_date" => "2026-07-28",
      "status" => "completed",
      "approval_status" => "approved",
      "allocations" => [],
      "metadata" => %{}
    }
  end

  if @bank_transfer_cases != [] do
    defp payload(:bank_transfer, context) do
      source_id = "bank-transfer-conformance-#{System.unique_integer([:positive])}"

      %{
        "transfer_id" => source_id,
        "source_id" => source_id,
        "source_system" => "test",
        "connection_id" => context.connection.id,
        "amount" => "100.00",
        "currency" => "USD",
        "destination_amount" => "100.00",
        "destination_currency" => "USD",
        "exchange_rate" => "1",
        "transfer_date" => "2026-07-28",
        "from_account_id" => context.deposit_account.id,
        "to_account_id" => context.transfer_account.id,
        "status" => "draft",
        "metadata" => %{}
      }
    end
  end

  defp payload(:credit_memo, context) do
    source_id = "credit-memo-conformance-#{System.unique_integer([:positive])}"

    %{
      "memo_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => context.connection.id,
      "document_number" => "CM-CONFORMANCE",
      "status" => "open",
      "approval_status" => "draft",
      "application_status" => "open",
      "currency" => "USD",
      "total_amount" => "100.00",
      "subtotal" => "100.00",
      "tax_amount" => "0.00",
      "discount_amount" => "0.00",
      "amount_applied" => "0.00",
      "amount_remaining" => "100.00",
      "document_date" => "2026-07-28",
      "effective_date" => "2026-07-28",
      "issued_at" => "2026-07-28T00:00:00Z",
      "billing_address" => %{},
      "shipping_address" => %{},
      "dimensions" => %{},
      "metadata" => %{"business_reference" => "shared-conformance"},
      "lines" => [credit_memo_line(context.account.id, "100.00")]
    }
  end

  defp payload(:sales_receipt, context) do
    source_id = "sales-receipt-conformance-#{System.unique_integer([:positive])}"

    %{
      "receipt_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => context.connection.id,
      "document_number" => "SR-CONFORMANCE",
      "status" => "draft",
      "approval_status" => "draft",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-28",
      "effective_date" => "2026-07-28",
      "receipt_date" => "2026-07-28",
      "revenue_account_id" => context.account.id,
      "deposit_to_account_id" => context.deposit_account.id,
      "billing_address" => %{},
      "shipping_address" => %{},
      "dimensions" => %{},
      "metadata" => %{"business_reference" => "shared-conformance"},
      "lines" => [sales_receipt_line(context.account.id, "100.00")]
    }
  end

  if @vendor_credit_cases != [] do
    defp payload(:vendor_credit, context) do
      source_id = "vendor-credit-conformance-#{System.unique_integer([:positive])}"

      %{
        "credit_id" => source_id,
        "source_id" => source_id,
        "source_system" => "api",
        "connection_id" => context.connection.id,
        "document_number" => "VC-CONFORMANCE",
        "status" => "draft",
        "approval_status" => "draft",
        "application_status" => "open",
        "currency" => "USD",
        "total_amount" => "100.00",
        "subtotal" => "100.00",
        "tax_amount" => "0.00",
        "discount_amount" => "0.00",
        "amount_applied" => "0.00",
        "amount_remaining" => "100.00",
        "document_date" => "2026-07-28",
        "effective_date" => "2026-07-28",
        "credit_date" => "2026-07-28",
        "vendor_id" => context.vendor.id,
        "billing_address" => %{},
        "shipping_address" => %{},
        "dimensions" => %{},
        "metadata" => %{"business_reference" => "shared-conformance"},
        "lines" => [vendor_credit_line(context.expense_account.id, "100.00")]
      }
    end
  end

  defp payload(:refund_receipt, context) do
    source_id = "refund-receipt-conformance-#{System.unique_integer([:positive])}"

    %{
      "refund_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => context.connection.id,
      "document_number" => "RR-CONFORMANCE",
      "status" => "succeeded",
      "reason" => "requested_by_customer",
      "memo" => "Shared conformance refund receipt",
      "currency" => "USD",
      "total_amount" => "100.00",
      "subtotal" => "100.00",
      "tax_amount" => "0.00",
      "discount_amount" => "0.00",
      "document_date" => "2026-07-28",
      "effective_date" => "2026-07-28",
      "refund_date" => "2026-07-28T00:00:00.000000Z",
      "deposit_to_account_id" => context.deposit_account.id,
      "billing_address" => %{},
      "shipping_address" => %{},
      "dimensions" => %{},
      "source_metadata" => %{},
      "metadata" => %{"business_reference" => "shared-conformance"},
      "lines" => [refund_receipt_line(context.deposit_account.id, "100.00")]
    }
  end

  defp payload(:vendor_bill, context) do
    source_id = "vendor-bill-conformance-#{System.unique_integer([:positive])}"

    %{
      "bill_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => context.connection.id,
      "document_number" => "VB-CONFORMANCE",
      "status" => "draft",
      "approval_status" => "draft",
      "payment_status" => "unpaid",
      "currency" => "USD",
      "total_amount" => "100.00",
      "amount_paid" => "0.00",
      "amount_remaining" => "100.00",
      "document_date" => "2026-07-29",
      "effective_date" => "2026-07-29",
      "bill_date" => "2026-07-29",
      "due_date" => "2026-08-29",
      "vendor_id" => context.vendor.id,
      "billing_address" => %{},
      "shipping_address" => %{},
      "dimensions" => %{},
      "metadata" => %{"business_reference" => "shared-conformance"},
      "lines" => [vendor_bill_line(context.expense_account.id, "100.00")]
    }
  end

  defp change_amount(:expense, payload, amount), do: Map.put(payload, "amount", amount)
  defp change_amount(:invoice, payload, amount), do: Map.put(payload, "total_amount", amount)
  defp change_amount(:payment, payload, amount), do: Map.put(payload, "amount", amount)

  if @deposit_cases != [] do
    defp change_amount(:deposit, payload, amount) do
      payload
      |> Map.put("total_amount", amount)
      |> put_in(["lines", Access.at(0), "amount"], amount)
    end
  end

  if @bill_payment_cases != [] do
    defp change_amount(:bill_payment, payload, amount), do: Map.put(payload, "amount", amount)
  end

  if @bank_transfer_cases != [] do
    defp change_amount(:bank_transfer, payload, amount) do
      payload
      |> Map.put("amount", amount)
      |> Map.put("destination_amount", amount)
    end
  end

  defp change_amount(:credit_memo, payload, amount) do
    payload
    |> Map.put("total_amount", amount)
    |> Map.put("subtotal", amount)
    |> Map.put("amount_remaining", amount)
    |> put_in(["lines", Access.at(0), "amount"], amount)
    |> put_in(["lines", Access.at(0), "unit_amount"], amount)
    |> put_in(["lines", Access.at(0), "taxable_amount"], amount)
  end

  defp change_amount(:sales_receipt, payload, amount) do
    payload
    |> Map.put("total_amount", amount)
    |> put_in(["lines", Access.at(0), "amount"], amount)
    |> put_in(["lines", Access.at(0), "unit_amount"], amount)
    |> put_in(["lines", Access.at(0), "taxable_amount"], amount)
  end

  defp change_amount(:refund_receipt, payload, amount) do
    payload
    |> Map.put("total_amount", amount)
    |> Map.put("subtotal", amount)
    |> put_in(["lines", Access.at(0), "amount"], amount)
    |> put_in(["lines", Access.at(0), "unit_amount"], amount)
    |> put_in(["lines", Access.at(0), "taxable_amount"], amount)
  end

  if @vendor_bill_cases != [] do
    defp change_amount(:vendor_bill, payload, amount) do
      payload
      |> Map.put("total_amount", amount)
      |> Map.put("amount_remaining", amount)
      |> put_in(["lines", Access.at(0), "amount"], amount)
      |> put_in(["lines", Access.at(0), "unit_amount"], amount)
      |> put_in(["lines", Access.at(0), "taxable_amount"], amount)
    end
  end

  if @vendor_credit_cases != [] do
    defp change_amount(:vendor_credit, payload, amount) do
      payload
      |> Map.put("total_amount", amount)
      |> Map.put("subtotal", amount)
      |> Map.put("amount_remaining", amount)
      |> put_in(["lines", Access.at(0), "amount"], amount)
      |> put_in(["lines", Access.at(0), "unit_amount"], amount)
      |> put_in(["lines", Access.at(0), "taxable_amount"], amount)
    end
  end

  defp forged_dependency_payload(:expense, context) do
    :expense
    |> payload(context)
    |> Map.put("connection_id", Ecto.UUID.generate())
  end

  defp forged_dependency_payload(:payment, context) do
    :payment
    |> payload(context)
    |> Map.put("deposit_to_account_id", Ecto.UUID.generate())
  end

  if @deposit_cases != [] do
    defp forged_dependency_payload(:deposit, context) do
      :deposit
      |> payload(context)
      |> Map.put("deposit_to_account_id", Ecto.UUID.generate())
    end
  end

  if @bill_payment_cases != [] do
    defp forged_dependency_payload(:bill_payment, context) do
      :bill_payment
      |> payload(context)
      |> Map.put("vendor_id", Ecto.UUID.generate())
    end
  end

  if @bank_transfer_cases != [] do
    defp forged_dependency_payload(:bank_transfer, context) do
      :bank_transfer
      |> payload(context)
      |> Map.put("to_account_id", Ecto.UUID.generate())
    end
  end

  defp forged_dependency_payload(:credit_memo, context) do
    :credit_memo
    |> payload(context)
    |> put_in(["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
  end

  defp forged_dependency_payload(:sales_receipt, context) do
    :sales_receipt
    |> payload(context)
    |> put_in(["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
  end

  defp forged_dependency_payload(:refund_receipt, context) do
    :refund_receipt
    |> payload(context)
    |> put_in(["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
  end

  if @vendor_bill_cases != [] do
    defp forged_dependency_payload(:vendor_bill, context) do
      :vendor_bill
      |> payload(context)
      |> put_in(["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
    end
  end

  if @vendor_credit_cases != [] do
    defp forged_dependency_payload(:vendor_credit, context) do
      :vendor_credit
      |> payload(context)
      |> put_in(["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
    end
  end

  defp assert_original_posting(:credit_memo, lines, context) do
    [receivable] =
      Ledger.get_account_by_slot!("ar", tenant: context.tenant.id, actor: context.actor)

    assert_posting_accounts(lines, context.account.id, receivable.id)
  end

  defp assert_original_posting(:vendor_bill, lines, context) do
    [payable] = Ledger.get_account_by_slot!("ap", tenant: context.tenant.id, actor: context.actor)
    assert_posting_accounts(lines, context.expense_account.id, payable.id)
  end

  defp assert_original_posting(:vendor_credit, lines, context) do
    [payable] = Ledger.get_account_by_slot!("ap", tenant: context.tenant.id, actor: context.actor)
    assert_posting_accounts(lines, payable.id, context.expense_account.id)
  end

  defp assert_original_posting(:sales_receipt, lines, context) do
    assert_posting_accounts(lines, context.deposit_account.id, context.account.id)
  end

  defp assert_original_posting(_resource, _lines, _context), do: :ok

  defp assert_posting_accounts(lines, debit_id, credit_id) do
    assert [%{account_id: ^debit_id, debit_amount: debit}] =
             Enum.filter(lines, &Decimal.gt?(&1.debit_amount || 0, 0))

    assert [%{account_id: ^credit_id, credit_amount: credit}] =
             Enum.filter(lines, &Decimal.gt?(&1.credit_amount || 0, 0))

    assert Decimal.equal?(debit, "100")
    assert Decimal.equal?(credit, "100")
  end

  defp effect_payload(:invoice, context),
    do: :invoice |> payload(context) |> Map.put("status", "approved")

  defp effect_payload(:credit_memo, context),
    do: :credit_memo |> payload(context) |> Map.put("approval_status", "approved")

  if @vendor_credit_cases != [] do
    defp effect_payload(:vendor_credit, context),
      do: :vendor_credit |> payload(context) |> Map.put("approval_status", "approved")
  end

  defp effect_payload(:vendor_bill, context),
    do:
      :vendor_bill
      |> payload(context)
      |> Map.merge(%{"status" => "approved", "approval_status" => "approved"})

  defp effect_payload(resource, context), do: payload(resource, context)

  defp effect_result(:payment, tenant, payload, context, first, _event1) do
    version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
    effect_event = event(PaymentSpec, context, 2, "complete", version)

    effect =
      run!(
        :payment,
        tenant,
        payload,
        context,
        effect_event,
        semantic_action: :complete
      )

    retry =
      run!(
        :payment,
        tenant,
        payload,
        context,
        effect_event,
        semantic_action: :complete
      )

    {effect, retry}
  end

  defp effect_result(resource, tenant, payload, context, first, event1) do
    {first, run!(resource, tenant, payload, context, event1)}
  end

  defp tombstone_payload(:invoice, context),
    do: :invoice |> payload(context) |> Map.put("status", "approved")

  defp tombstone_payload(resource, context), do: payload(resource, context)

  defp tombstone_semantics(:expense), do: {:void, :void}
  defp tombstone_semantics(:invoice), do: {:delete, :tombstone}
  defp tombstone_semantics(:payment), do: {:void, :void}

  if @deposit_cases != [] do
    defp tombstone_semantics(:deposit), do: {:delete, :tombstone}
  end

  if @bill_payment_cases != [] do
    defp tombstone_semantics(:bill_payment), do: {:delete, :tombstone}
  end

  if @bank_transfer_cases != [] do
    defp tombstone_semantics(:bank_transfer), do: {:delete, :tombstone}
  end

  defp tombstone_semantics(:credit_memo), do: {:delete, :tombstone}
  defp tombstone_semantics(:sales_receipt), do: {:void, :void}
  defp tombstone_semantics(:refund_receipt), do: {:void, :void}

  if @vendor_bill_cases != [] do
    defp tombstone_semantics(:vendor_bill), do: {:delete, :tombstone}
  end

  if @vendor_credit_cases != [] do
    defp tombstone_semantics(:vendor_credit), do: {:delete, :tombstone}
  end

  defp credit_memo_line(account_id, amount) do
    %{
      "line_key" => "provider-line-1",
      "line_ref" => "provider-line-1",
      "line_type" => "product",
      "description" => "Shared conformance credit memo",
      "amount" => amount,
      "quantity" => "1",
      "unit_amount" => amount,
      "account_id" => account_id,
      "account_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "discount_amount" => "0",
      "return_quantity" => "1",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  if @vendor_credit_cases != [] do
    defp vendor_credit_line(account_id, amount) do
      %{
        "line_key" => "provider-line-1",
        "line_ref" => "provider-line-1",
        "line_type" => "product",
        "description" => "Shared conformance vendor credit",
        "amount" => amount,
        "currency" => "USD",
        "quantity" => "1",
        "unit_amount" => amount,
        "account_id" => account_id,
        "account_code" => nil,
        "tax_amount" => "0",
        "taxable_amount" => amount,
        "tax_rate" => "0",
        "discount_amount" => "0",
        "dimensions" => %{},
        "metadata" => %{}
      }
    end
  end

  defp sales_receipt_line(account_id, amount) do
    %{
      "line_key" => "provider-line-1",
      "line_ref" => "provider-line-1",
      "line_type" => "product",
      "description" => "Shared conformance sales receipt",
      "amount" => amount,
      "quantity" => "1",
      "unit_amount" => amount,
      "account_id" => account_id,
      "account_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "discount_amount" => "0",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp refund_receipt_line(account_id, amount) do
    %{
      "line_key" => "provider-refund-line-1",
      "line_ref" => "provider-refund-line-1",
      "line_type" => "product",
      "description" => "Shared conformance refund receipt",
      "amount" => amount,
      "quantity" => "1",
      "unit_amount" => amount,
      "account_id" => account_id,
      "account_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "discount_amount" => "0",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp vendor_bill_line(account_id, amount) do
    %{
      "line_key" => "provider-vendor-bill-line-1",
      "line_ref" => "provider-vendor-bill-line-1",
      "line_type" => "product",
      "description" => "Shared conformance vendor bill",
      "amount" => amount,
      "quantity" => "1",
      "unit_amount" => amount,
      "account_id" => account_id,
      "account_code" => nil,
      "tax_amount" => "0",
      "taxable_amount" => amount,
      "tax_rate" => "0",
      "discount_amount" => "0",
      "dimensions" => %{},
      "metadata" => %{}
    }
  end

  defp contract_context(tenant_id, stage) do
    MutationContext.for_system(tenant_id,
      executor_id: "resource-contract-fault-test",
      executor_version: "v1",
      executor_digest: String.duplicate("d", 64),
      idempotency_scope: "resource-contract-fault-test:#{stage}",
      idempotency_key: Ecto.UUID.generate(),
      accepted_at: @accepted_at
    )
  end

  defp contract_event(context, key) do
    MutationEventContext.new!(context,
      event_idempotency_scope: "#{context.idempotency_scope}:provenance-contract",
      event_idempotency_key: key,
      group_ordinal: 1,
      accepted_at: context.accepted_at
    )
  end

  defp contract_payload(connection_id, source_id) do
    canonical =
      CanonicalExpense.from_payload(%{
        expense_id: source_id,
        source_id: source_id,
        source_system: "contract-test",
        connection_id: connection_id,
        amount: "100.00",
        currency: "USD",
        expense_date: ~D[2026-07-28],
        status: "approved",
        metadata: %{}
      })

    {canonical, CanonicalExpense.to_map(canonical)}
  end
end
