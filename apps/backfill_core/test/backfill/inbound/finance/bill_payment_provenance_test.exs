# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BillPaymentProvenanceTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Inbound.Finance.BillPaymentReactor
  alias Backfill.Provenance.Adapters.BillPayment, as: BillPaymentAdapter
  alias Backfill.Provenance.Codecs.BillPayment, as: BillPaymentCodec

  alias Backfill.Provenance.{
    BillPaymentApplication,
    BillPaymentVendorBillChild,
    GlMutationRegistry,
    ResourceAtomicCompanion,
    ResourceContract
  }

  alias Backfill.Provenance.Specs.BillPayment, as: BillPaymentSpec

  test "the bill payment spec declares its reactor, actions, and atomic companions" do
    assert ResourceContract.validate_spec(BillPaymentSpec) == :ok
    assert BillPaymentSpec.resource_id() == :bill_payment
    assert BillPaymentSpec.document_type() == "finance.bill_payment"
    assert BillPaymentSpec.codec() == BillPaymentCodec
    assert BillPaymentSpec.adapter() == BillPaymentAdapter
    assert BillPaymentSpec.reactor() == BillPaymentReactor
    assert BillPaymentReactor.__resource_writer_step__() == BillPaymentSpec.reactor_entrypoint()
    assert BillPaymentSpec.actor_actions() == [:create, :update, :void, :delete]

    assert BillPaymentApplication in ResourceAtomicCompanion.registered_modules()
    assert BillPaymentVendorBillChild in ResourceAtomicCompanion.registered_modules()
  end

  if GlMutationRegistry.registered_spec?(BillPaymentSpec) do
    import Ecto.Query

    alias Backfill.AccountsFixtures
    alias Backfill.Actor
    alias Backfill.Domains.Ledger

    alias Backfill.Inbound.Finance.{
      BillPaymentWorkflow,
      VendorBillWorkflow
    }

    alias Backfill.Policies.Engine
    alias Backfill.Repo

    alias Backfill.Resources.{
      CanonicalMutation,
      CanonicalVersion,
      DocumentEdge,
      LedgerMutationGroup
    }

    alias Backfill.Resources.Finance.{
      Account,
      BillPayment,
      JournalEntry,
      VendorBill
    }

    alias Backfill.TenantsFixtures
    alias Backfill.Test.TenantRecords
    alias Backfill.Workers.RunPoliciesWorker

    @accepted_at ~U[2026-07-30 08:09:10.123456Z]

    setup do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})

      expense =
        Ledger.create_canonical_account!(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "bill-payment-expense-#{System.unique_integer([:positive])}",
            name: "Bill Payment Expense Without Code",
            type: "expense",
            sub_type: "operating_expense",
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
            source_id: "bill-payment-vendor-#{System.unique_integer([:positive])}",
            name: "Bill Payment Provenance Vendor",
            currency: "USD"
          },
          tenant: tenant.id,
          authorize?: false
        )

      Repo.with_tenant(tenant.id, fn ->
        assert {1, _} = Repo.update_all(where(Account, id: ^expense.id), set: [code: nil])
      end)

      %{
        actor: Actor.new(user, tenant, tenant_user),
        expense: expense,
        tenant: tenant,
        user: user,
        vendor: vendor
      }
    end

    test "root, reciprocal VendorBill children, balances, retry, and allocation identity are exact",
         context do
      bill1 = vendor_bill!(context, "bill-payment-atomic-1")
      bill2 = vendor_bill!(context, "bill-payment-atomic-2")
      key = "bill-payment-create-#{Ecto.UUID.generate()}"
      baseline_jobs = length(all_enqueued(worker: RunPoliciesWorker))

      payload =
        payment_payload(context, [
          allocation("allocation-b", bill2.id, "40"),
          allocation("allocation-a", bill1.id, "60")
        ])

      assert {:ok, first} =
               BillPaymentWorkflow.process(context.tenant, payload,
                 actor: context.actor,
                 actor_provenance: provenance(:ui, :create, key),
                 quarantine?: false
               )

      root = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)
      group = TenantRecords.get!(context.tenant.id, LedgerMutationGroup, first.mutation_group_id)
      payment = TenantRecords.get!(context.tenant.id, BillPayment, first.document_id)

      assert group.group_kind == :ui
      assert group.actor_id == context.user.id
      assert group.status == :committed
      assert root.group_ordinal == 1
      assert root.command["application_evidence"] == root.read_set["application_evidence"]
      assert root.command["application_evidence"]["kind"] == "bill_payment_application"

      children =
        CanonicalMutation
        |> where(
          [mutation],
          mutation.tenant_id == ^context.tenant.id and
            mutation.mutation_group_id == ^group.id and mutation.id != ^root.id
        )
        |> order_by([mutation], asc: mutation.group_ordinal)
        |> then(&TenantRecords.all(context.tenant.id, &1))

      assert Enum.map(children, & &1.document_id) == Enum.sort([bill1.id, bill2.id])

      assert Enum.all?(children, fn child ->
               child.causation_mutation_id == root.id and child.root_mutation_id == root.id and
                 get_in(child.command, ["payment_evidence", "state", "root_mutation_id"]) ==
                   root.id
             end)

      edges = payment_edges(context.tenant.id, payment.id)
      assert Enum.map(edges, & &1.target_document_id) == Enum.sort([bill1.id, bill2.id])

      for edge <- edges do
        child = Enum.find(children, &(&1.document_id == edge.target_document_id))
        assert edge.metadata["application_status"] == "active"
        assert edge.metadata["bill_payment_mutation_id"] == root.id
        assert edge.metadata["vendor_bill_mutation_id"] == child.id
        assert edge.metadata["vendor_bill_version_id"] == child.result_version_id

        assert edge.metadata["application_evidence_digest"] ==
                 root.command["application_evidence"]["digest"]
      end

      assert_vendor_bill_balance!(context.tenant.id, bill1.id, "60", "40", :partially_paid)
      assert_vendor_bill_balance!(context.tenant.id, bill2.id, "40", "60", :partially_paid)
      assert length(all_enqueued(worker: RunPoliciesWorker)) == baseline_jobs + 3

      counts = mutation_counts(context.tenant.id)

      assert {:ok, retry} =
               BillPaymentWorkflow.process(
                 context.tenant,
                 Map.put(payload, "allocations", Enum.reverse(payload["allocations"])),
                 actor: context.actor,
                 actor_provenance:
                   provenance(:ui, :create, key,
                     executor_version: "post-deploy-v2",
                     executor_digest: String.duplicate("e", 64)
                   ),
                 quarantine?: false
               )

      assert retry.mutation_id == first.mutation_id
      assert retry.document_version_id == first.document_version_id
      assert mutation_counts(context.tenant.id) == counts
    end

    test "update preserves allocation identity and delete tombstones and withdraws atomically",
         context do
      bill1 = vendor_bill!(context, "bill-payment-reconcile-1")
      bill2 = vendor_bill!(context, "bill-payment-reconcile-2")

      assert {:ok, created} =
               BillPaymentWorkflow.process(
                 context.tenant,
                 payment_payload(context, [
                   allocation("stable-allocation", bill1.id, "60"),
                   allocation("withdrawn-allocation", bill2.id, "40")
                 ]),
                 actor: context.actor,
                 actor_provenance: provenance(:api, :create, "create-#{Ecto.UUID.generate()}"),
                 quarantine?: false
               )

      payment = TenantRecords.get!(context.tenant.id, BillPayment, created.document_id)

      created_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

      update_payload =
        created_version.payload
        |> Map.put("payment_id", payment.source_id)
        |> Map.put("allocations", [%{"bill_id" => bill1.id, "amount" => "70"}])
        |> Map.put("amount", "100")
        |> Map.put("bill_id", bill1.id)

      assert {:ok, updated} =
               BillPaymentWorkflow.process(context.tenant, update_payload,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:api, :update, "update-#{Ecto.UUID.generate()}",
                     target_document_id: payment.id
                   ),
                 quarantine?: false
               )

      updated_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, updated.document_version_id)

      assert hd(updated_version.payload["allocations"])["allocation_id"] == "stable-allocation"

      [active, withdrawn] =
        context.tenant.id
        |> payment_edges(payment.id)
        |> Enum.sort_by(& &1.target_document_id)

      edge_by_bill = Map.new([active, withdrawn], &{&1.target_document_id, &1})
      assert edge_by_bill[bill1.id].metadata["application_status"] == "active"
      assert edge_by_bill[bill1.id].metadata["amount"] == "70"
      assert edge_by_bill[bill1.id].source_ref == "stable-allocation"
      assert edge_by_bill[bill2.id].metadata["application_status"] == "withdrawn"
      assert edge_by_bill[bill2.id].source_ref == "withdrawn-allocation"
      assert_vendor_bill_balance!(context.tenant.id, bill1.id, "70", "30", :partially_paid)
      assert_vendor_bill_balance!(context.tenant.id, bill2.id, "0", "100", :unpaid)

      delete_key = "delete-#{Ecto.UUID.generate()}"

      assert {:ok, deleted} =
               BillPaymentWorkflow.delete(context.tenant, payment, :delete,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:api, :delete, delete_key, target_document_id: payment.id)
               )

      assert deleted.status == :void

      delete_root =
        CanonicalMutation
        |> where(
          [mutation],
          mutation.tenant_id == ^context.tenant.id and mutation.document_id == ^payment.id
        )
        |> then(&TenantRecords.all(context.tenant.id, &1))
        |> Enum.find(&(&1.command["semantic_action"] == "delete"))

      assert TenantRecords.get!(
               context.tenant.id,
               CanonicalVersion,
               delete_root.result_version_id
             ).version_type == :tombstone

      assert Enum.all?(payment_edges(context.tenant.id, payment.id), &withdrawn_edge?/1)
      assert_vendor_bill_balance!(context.tenant.id, bill1.id, "0", "100", :unpaid)

      before_retry = mutation_counts(context.tenant.id)

      assert {:ok, retried} =
               BillPaymentWorkflow.delete(context.tenant, payment, :delete,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:api, :delete, delete_key,
                     target_document_id: payment.id,
                     executor_version: "post-deploy-v2"
                   )
               )

      assert retried.status == :void
      assert mutation_counts(context.tenant.id) == before_retry
    end

    test "cross-tenant, cross-vendor, overbalance, and injected faults roll back every effect",
         context do
      bill = vendor_bill!(context, "bill-payment-rejected")

      unrelated_vendor =
        Ledger.create_canonical_vendor!(
          %{
            tenant_id: context.tenant.id,
            source_system: "manual",
            source_id: "unrelated-bill-payment-vendor-#{Ecto.UUID.generate()}",
            name: "Unrelated Vendor",
            currency: "USD"
          },
          tenant: context.tenant.id,
          authorize?: false
        )

      unrelated_bill =
        vendor_bill!(
          %{context | vendor: unrelated_vendor},
          "unrelated-vendor-bill"
        )

      other_tenant = TenantsFixtures.tenant_fixture()

      other_vendor =
        Ledger.create_canonical_vendor!(
          %{
            tenant_id: other_tenant.id,
            source_system: "manual",
            source_id: "other-bill-payment-vendor",
            name: "Other Vendor",
            currency: "USD"
          },
          tenant: other_tenant.id,
          authorize?: false
        )

      other_expense =
        Ledger.create_canonical_account!(
          %{
            tenant_id: other_tenant.id,
            source_system: "manual",
            source_id: "other-bill-payment-expense",
            name: "Other Expense",
            type: "expense",
            sub_type: "operating_expense",
            active: true
          },
          tenant: other_tenant.id,
          authorize?: false
        )

      other_bill =
        vendor_bill!(
          %{
            context
            | tenant: other_tenant,
              vendor: other_vendor,
              expense: other_expense,
              actor: nil
          },
          "other-tenant-bill",
          actor: false
        )

      baseline = mutation_counts(context.tenant.id)
      baseline_jobs = length(all_enqueued(worker: RunPoliciesWorker))

      for {bill_id, amount, expected} <- [
            {other_bill.id, "100", :bill_payment_vendor_bill_dependency_missing},
            {unrelated_bill.id, "100", :bill_payment_vendor_bill_vendor_mismatch},
            {bill.id, "101", :bill_payment_allocation_exceeds_payment}
          ] do
        result =
          BillPaymentWorkflow.process(
            context.tenant,
            payment_payload(context, [allocation("rejected", bill_id, amount)]),
            actor: context.actor,
            actor_provenance:
              provenance(:mcp, :create, "rejected-#{expected}-#{Ecto.UUID.generate()}"),
            quarantine?: false
          )

        assert match?({:error, _reason}, result)
        assert inspect(result) =~ Atom.to_string(expected)
        assert mutation_counts(context.tenant.id) == baseline
      end

      for stage <- [
            :after_bill_payment,
            {:after_edge, bill.id},
            {:after_vendor_bill, bill.id}
          ] do
        result =
          BillPaymentWorkflow.process(
            context.tenant,
            payment_payload(context, [allocation("rollback", bill.id, "100")]),
            actor: context.actor,
            actor_provenance:
              provenance(:mcp, :create, "rollback-#{inspect(stage)}-#{Ecto.UUID.generate()}"),
            bill_payment_application_fault: stage,
            quarantine?: false
          )

        assert match?({:error, _reason}, result)
        assert inspect(result) =~ "bill_payment_application_fault"
        assert mutation_counts(context.tenant.id) == baseline
        assert_vendor_bill_balance!(context.tenant.id, bill.id, "0", "100", :unpaid)
      end

      assert length(all_enqueued(worker: RunPoliciesWorker)) == baseline_jobs
    end

    @tag sandbox_isolation: "repeatable read"
    test "legacy type transition, policy retry, journal effect, and tombstone reversal are retained",
         context do
      bill = vendor_bill!(context, "bill-payment-policy")
      payload = payment_payload(context, [allocation("legacy-allocation", bill.id, "100")])

      assert {:ok, legacy} =
               Reactor.run(BillPaymentReactor, %{
                 tenant: context.tenant,
                 payload:
                   payload
                   |> Map.put("payment_id", "legacy-payment-#{Ecto.UUID.generate()}")
                   |> Map.put("source_system", "legacy")
                   |> Map.put("connection_id", nil)
               })

      legacy_payment = TenantRecords.get!(context.tenant.id, BillPayment, legacy.document_id)

      legacy_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.document_version_id)

      assert legacy_version.document_type == "bill_payment"

      assert {:ok, transitioned} =
               BillPaymentWorkflow.process(
                 context.tenant,
                 legacy_version.payload
                 |> Map.put("payment_id", legacy_payment.source_id)
                 |> Map.put("amount", "90")
                 |> put_in(["allocations", Access.at(0), "amount"], "90"),
                 actor: context.actor,
                 actor_provenance:
                   provenance(:api, :update, "transition-#{Ecto.UUID.generate()}",
                     target_document_id: legacy_payment.id
                   ),
                 quarantine?: false
               )

      document_types =
        CanonicalVersion
        |> where(
          [version],
          version.tenant_id == ^context.tenant.id and
            version.document_id == ^legacy_payment.id
        )
        |> order_by([version], asc: version.version_sequence)
        |> then(&TenantRecords.all(context.tenant.id, &1))
        |> Enum.map(& &1.document_type)

      assert document_types == ["bill_payment", "finance.bill_payment", "finance.bill_payment"]

      version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, transitioned.document_version_id)

      assert {:ok, [first_run]} = Engine.run_for_canonical(version)
      assert {:ok, run} = first_run
      assert run.journal_entry_id
      assert {:ok, [ok: :already_processed]} = Engine.run_for_canonical(version)

      payment = TenantRecords.get!(context.tenant.id, BillPayment, legacy_payment.id)

      assert {:ok, _deleted} =
               BillPaymentWorkflow.delete(context.tenant, payment, :delete,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:api, :delete, "policy-delete-#{Ecto.UUID.generate()}",
                     target_document_id: payment.id
                   )
               )

      tombstone =
        CanonicalVersion
        |> where(
          [candidate],
          candidate.tenant_id == ^context.tenant.id and
            candidate.document_id == ^payment.id and candidate.latest == true
        )
        |> then(&TenantRecords.one!(context.tenant.id, &1))

      assert tombstone.version_type == :tombstone
      assert {:ok, {:tombstone_reversed, reversed_count}} = Engine.run_for_canonical(tombstone)
      assert reversed_count >= 1

      journal = TenantRecords.get!(context.tenant.id, JournalEntry, run.journal_entry_id)
      assert journal.status in [:superseded, :reversed]
    end

    test "a payment cannot settle a bill after an accepted void", context do
      bill = vendor_bill!(context, "void-before-payment")

      assert {:ok, voided} =
               VendorBillWorkflow.process(context.tenant, bill,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:ui, :void, Ecto.UUID.generate(), target_document_id: bill.id),
                 quarantine?: false
               )

      assert voided.approval_status == :void
      baseline_versions = TenantRecords.count(context.tenant.id, CanonicalVersion)
      baseline_mutations = TenantRecords.count(context.tenant.id, CanonicalMutation)
      baseline_jobs = length(all_enqueued(worker: RunPoliciesWorker))

      assert {:error, reason} =
               BillPaymentWorkflow.process(
                 context.tenant,
                 payment_payload(context, [allocation("voided-bill", bill.id, "100")]),
                 actor: context.actor,
                 actor_provenance: provenance(:ui, :create, Ecto.UUID.generate()),
                 quarantine?: false
               )

      assert inspect(reason) =~ "vendor_bill_voided_payment_forbidden"
      assert TenantRecords.count(context.tenant.id, BillPayment) == 0
      assert TenantRecords.count(context.tenant.id, DocumentEdge) == 0
      assert TenantRecords.count(context.tenant.id, CanonicalVersion) == baseline_versions
      assert TenantRecords.count(context.tenant.id, CanonicalMutation) == baseline_mutations
      assert length(all_enqueued(worker: RunPoliciesWorker)) == baseline_jobs
      assert TenantRecords.get!(context.tenant.id, VendorBill, bill.id).approval_status == :void

      assert Decimal.eq?(
               TenantRecords.get!(context.tenant.id, VendorBill, bill.id).amount_paid,
               0
             )
    end

    defp vendor_bill!(context, suffix, opts \\ []) do
      actor? = Keyword.get(opts, :actor, true)
      actor = if actor?, do: context.actor, else: nil
      key = "vendor-bill-#{suffix}-#{Ecto.UUID.generate()}"

      workflow_opts =
        if actor do
          [
            actor: actor,
            actor_provenance: provenance(:api, :create, key),
            quarantine?: false
          ]
        else
          []
        end

      assert {:ok, result} =
               VendorBillWorkflow.process(
                 context.tenant,
                 vendor_bill_payload(context, suffix),
                 workflow_opts
               )

      TenantRecords.get!(context.tenant.id, VendorBill, result.document_id)
    end

    defp vendor_bill_payload(context, suffix) do
      source_id = "#{suffix}-#{Ecto.UUID.generate()}"

      %{
        "bill_id" => source_id,
        "source_id" => source_id,
        "source_system" => "api",
        "document_number" => suffix,
        "status" => "approved",
        "approval_status" => "approved",
        "payment_status" => "unpaid",
        "currency" => "USD",
        "total_amount" => "100",
        "amount_paid" => "0",
        "amount_remaining" => "100",
        "document_date" => "2026-07-30",
        "effective_date" => "2026-07-30",
        "bill_date" => "2026-07-30",
        "due_date" => "2026-08-30",
        "vendor_id" => context.vendor.id,
        "billing_address" => %{},
        "shipping_address" => %{},
        "dimensions" => %{},
        "metadata" => %{},
        "lines" => [
          %{
            "line_key" => "#{suffix}-line",
            "line_ref" => "#{suffix}-line",
            "line_type" => "product",
            "description" => "Bill payment provenance payable",
            "amount" => "100",
            "quantity" => "1",
            "unit_amount" => "100",
            "account_id" => context.expense.id,
            "account_code" => nil,
            "tax_amount" => "0",
            "taxable_amount" => "100",
            "tax_rate" => "0",
            "discount_amount" => "0",
            "dimensions" => %{},
            "metadata" => %{}
          }
        ]
      }
    end

    defp payment_payload(context, allocations) do
      %{
        "vendor_id" => context.vendor.id,
        "amount" => "100",
        "currency" => "USD",
        "payment_date" => "2026-07-30",
        "payment_method" => "ach",
        "status" => "completed",
        "approval_status" => "approved",
        "allocations" => allocations,
        "metadata" => %{}
      }
    end

    defp allocation(allocation_id, bill_id, amount) do
      %{
        "allocation_id" => allocation_id,
        "bill_id" => bill_id,
        "amount" => amount,
        "allocated_on" => "2026-07-30"
      }
    end

    defp provenance(surface, action, key, opts \\ []) do
      Keyword.merge(
        [
          surface: surface,
          action: action,
          idempotency_key: key,
          correlation_id: "correlation-#{key}",
          accepted_at: @accepted_at,
          executor_id: "bill-payment-provenance-test",
          executor_version: "test-v1",
          executor_digest: String.duplicate("d", 64)
        ],
        opts
      )
    end

    defp payment_edges(tenant_id, bill_payment_id) do
      DocumentEdge
      |> where(
        [edge],
        edge.tenant_id == ^tenant_id and edge.source_document_id == ^bill_payment_id and
          edge.edge_type == :settles and edge.target_document_type == "vendor_bill"
      )
      |> order_by([edge], asc: edge.target_document_id)
      |> then(&TenantRecords.all(tenant_id, &1))
    end

    defp withdrawn_edge?(edge), do: edge.metadata["application_status"] == "withdrawn"

    defp assert_vendor_bill_balance!(tenant_id, bill_id, paid, remaining, status) do
      bill = TenantRecords.get!(tenant_id, VendorBill, bill_id)
      assert bill.tenant_id == tenant_id
      assert Decimal.eq?(bill.amount_paid, Decimal.new(paid))
      assert Decimal.eq?(bill.amount_remaining, Decimal.new(remaining))
      assert bill.payment_status == status
    end

    defp mutation_counts(tenant_id) do
      %{
        bill_payments: tenant_count(BillPayment, tenant_id),
        edges: tenant_count(DocumentEdge, tenant_id),
        groups: tenant_count(LedgerMutationGroup, tenant_id),
        mutations: tenant_count(CanonicalMutation, tenant_id),
        versions: tenant_count(CanonicalVersion, tenant_id)
      }
    end

    defp tenant_count(resource, tenant_id) do
      resource
      |> where([record], record.tenant_id == ^tenant_id)
      |> then(&TenantRecords.count(tenant_id, &1))
    end
  else
    test "the registry excludes the inactive bill payment spec" do
      refute GlMutationRegistry.registered_spec?(BillPaymentSpec)
    end
  end
end
