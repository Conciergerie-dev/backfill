# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PaymentProvenanceTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Documents.Versioning
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.{PaymentReactor, PaymentWorkflow}

  alias Backfill.Provenance.{
    DocumentTypeTransition,
    HookExecutionEvidence,
    MutationContext,
    MutationEventContext,
    StoredIntegrity
  }

  alias Backfill.Provenance.Adapters.Payment, as: PaymentAdapter
  alias Backfill.Provenance.Codecs.Payment, as: PaymentCodec
  alias Backfill.Provenance.Specs.Payment, as: PaymentSpec
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup,
    PolicyRun
  }

  alias Backfill.Resources.Finance.{Account, Invoice, JournalEntry, Payment}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.RunPoliciesWorker
  alias Ecto.Adapters.SQL.Sandbox
  alias Reactor

  @accepted_at ~U[2026-07-26 08:09:10.123456Z]

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "payment-provenance-#{System.unique_integer([:positive])}",
          label: "Payment Provenance",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    context =
      MutationContext.for_system(tenant.id,
        executor_id: "payment-resource-writer-test",
        executor_version: "v1",
        executor_digest: String.duplicate("a", 64),
        idempotency_scope: "payment-resource-writer-test",
        idempotency_key: Ecto.UUID.generate(),
        accepted_at: @accepted_at
      )

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      TenantsFixtures.delete_committed_tenant!(tenant.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    %{tenant: tenant, connection: connection, context: context}
  end

  test "create, retry, equal no-op, and A to B to A retain one reciprocal occurrence each",
       context do
    a = payload(context.connection.id)
    event1 = event(context.context, 1, "create")
    first = process!(context, a, event1)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)
    payment1 = TenantRecords.get!(context.tenant.id, Payment, first.document_id)

    accepted_occurred_at = DateTime.truncate(@accepted_at, :second)
    assert DateTime.compare(payment1.occurred_at, accepted_occurred_at) == :eq
    assert version1.payload["occurred_at"] == DateTime.to_iso8601(payment1.occurred_at)
    assert version1.document_type == "finance.payment"
    assert version1.mutation_id == mutation1.id
    assert mutation1.result_version_id == version1.id
    assert mutation1.result_content_hash == version1.canonical_content_hash
    assert mutation1.command_codec_version == 1
    assert mutation1.operation == :create

    retry = process!(context, a, event1)
    assert retry.mutation_id == mutation1.id
    assert retry.document_version_id == version1.id

    event2 = event(context.context, 2, "equal", version1)
    equal = process!(context, a, event2)
    assert equal.mutation_outcome == :no_op
    assert equal.document_version_id == version1.id

    equal_mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, equal.mutation_id)
    assert equal_mutation.outcome == :no_op
    assert equal_mutation.result_version_id == nil

    b = Map.put(a, "amount", "125.00")
    changed = process!(context, b, event(context.context, 3, "b", version1))

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, changed.document_version_id)

    assert version2.parent_version_id == version1.id

    assert TenantRecords.get!(context.tenant.id, CanonicalMutation, changed.mutation_id).command_codec_version ==
             2

    restored = process!(context, a, event(context.context, 4, "a-again", version2))

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, restored.document_version_id)

    assert version3.parent_version_id == version2.id
    assert version3.id != version1.id
    assert version3.canonical_content_hash == version1.canonical_content_hash
    assert count(CanonicalVersion, context.tenant.id, first.document_id) == 3
    assert count(CanonicalMutation, context.tenant.id, first.document_id) == 4

    version_ids = MapSet.new([version1.id, version2.id, version3.id])
    assert length(policy_jobs(version_ids)) == 3

    assert {:ok, %{version: ^version3}} =
             StoredIntegrity.current_head(
               context.tenant.id,
               first.document_id,
               ["finance.payment"]
             )
  end

  test "an explicit atom-key occurred_at is not replaced by accepted time", context do
    occurred_at = ~U[2026-07-25 04:05:06Z]

    payment_payload =
      context.connection.id
      |> payload()
      |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value} end)
      |> Map.put(:occurred_at, occurred_at)

    result = process!(context, payment_payload, event(context.context, 1, "atom-occurred-at"))
    payment = TenantRecords.get!(context.tenant.id, Payment, result.document_id)

    assert DateTime.compare(payment.occurred_at, occurred_at) == :eq
  end

  test "changed intent, stale base, tenant mixing, and a missing authoritative account fail closed",
       context do
    base_payload = payload(context.connection.id)
    event1 = event(context.context, 1, "create")
    first = process!(context, base_payload, event1)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        Map.put(base_payload, "amount", "999.00"),
        trusted_opts(context.context, event1)
      ),
      "event_idempotency_conflict"
    )

    second_payload = Map.put(base_payload, "amount", "125.00")
    second = process!(context, second_payload, event(context.context, 2, "update", version1))
    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        Map.put(base_payload, "amount", "150.00"),
        trusted_opts(context.context, event(context.context, 3, "stale", version1))
      ),
      "stale_expected_base"
    )

    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, version2.id).latest

    assert Decimal.equal?(
             TenantRecords.get!(context.tenant.id, Payment, first.document_id).amount,
             Decimal.new("125")
           )

    missing_account_payload =
      base_payload
      |> Map.put("payment_id", "payment-missing-account")
      |> Map.put("source_id", "payment-missing-account")
      |> Map.put("deposit_to_account_id", Ecto.UUID.generate())

    account_context = mutation_context(context.tenant.id, "missing-account")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        missing_account_payload,
        trusted_opts(account_context, event(account_context, 1, "create"))
      ),
      "payment_account_dependency_invalid"
    )

    other_tenant = TenantsFixtures.tenant_fixture()
    on_exit(fn -> TenantsFixtures.delete_committed_tenant!(other_tenant.id) end)
    other_context = mutation_context(other_tenant.id, "wrong-tenant")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        base_payload,
        trusted_opts(other_context, event(other_context, 1, "wrong-tenant"))
      ),
      "tenant_mismatch"
    )

    assert count(CanonicalVersion, context.tenant.id, first.document_id) == 2
  end

  test "the Payment spec exposes only real Ash actions and dependency failures stay precise",
       context do
    assert PaymentSpec.actor_actions() == [
             :apply,
             :bulk_assign_deposit_account,
             :create,
             :update,
             :complete,
             :void,
             :delete,
             :link_to_payout
           ]

    refute :confirm in PaymentSpec.actor_actions()

    assert {:error, :payment_dependency_payload_missing} =
             PaymentAdapter.prepare_dependencies(context.tenant, [])

    assert {:error, :payment_occurred_at_missing} =
             PaymentAdapter.persist_version(%{document: %{occurred_at: nil}})
  end

  test "FX reads fail closed and bind normalized accepted-input evidence", context do
    base_payload =
      context.connection.id
      |> payload()
      |> Map.merge(%{
        "source_currency" => "EUR",
        "settlement_currency" => "USD"
      })

    missing_context = mutation_context(context.tenant.id, "missing-fx")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        base_payload,
        trusted_opts(missing_context, event(missing_context, 1, "missing-fx"))
      ),
      "payment_fx_dependency_missing"
    )

    for invalid_rate <- ["0", "-1"] do
      invalid_context = mutation_context(context.tenant.id, "invalid-fx-#{invalid_rate}")

      invalid_payload =
        base_payload
        |> Map.put("payment_id", "payment-invalid-fx-#{invalid_rate}")
        |> Map.put("source_id", "payment-invalid-fx-#{invalid_rate}")
        |> Map.put("exchange_rate", invalid_rate)

      assert_processing_error(
        PaymentWorkflow.process(
          context.tenant,
          invalid_payload,
          trusted_opts(
            invalid_context,
            event(invalid_context, 1, "invalid-fx-#{invalid_rate}")
          )
        ),
        "payment_fx_dependency_invalid"
      )
    end

    assert {:error, :payment_fx_dependency_invalid} =
             PaymentAdapter.prepare_dependencies(context.tenant,
               provenance_payload: Map.put(base_payload, "exchange_rate", "not-a-rate")
             )

    accepted_context = mutation_context(context.tenant.id, "accepted-fx")

    accepted_payload =
      base_payload
      |> Map.put("payment_id", "payment-accepted-fx")
      |> Map.put("source_id", "payment-accepted-fx")
      |> Map.put("exchange_rate", "1.2500")

    accepted =
      process!(
        %{context | context: accepted_context},
        accepted_payload,
        event(accepted_context, 1, "accepted-fx")
      )

    accepted_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, accepted.mutation_id)

    assert accepted_mutation.read_set["entity_reads"]["fx"] == %{
             "authority" => "accepted_input",
             "exchange_rate" => "1.25",
             "settlement_currency" => "USD",
             "source_currency" => "EUR"
           }
  end

  @tag :production_shaped
  test "authenticated Invoice head evidence remains locked until the transaction commits",
       context do
    invoice = invoice!(context, "locked-invoice-head")
    parent = self()

    holder =
      Task.async(fn ->
        Repo.with_tenant(context.tenant.id, fn ->
          assert {:ok, _dependencies} =
                   PaymentAdapter.prepare_dependencies(context.tenant,
                     provenance_payload: %{
                       "source_system" => "test",
                       "connection_id" => context.connection.id,
                       "invoice_id" => invoice.id,
                       "allocations" => []
                     }
                   )

          send(parent, :invoice_head_locked)

          receive do
            :release_invoice_head -> :ok
          end
        end)
      end)

    assert_receive :invoice_head_locked, 5_000

    successor =
      Task.async(fn ->
        send(parent, :invoice_successor_started)

        Versioning.create_version(invoice, "finance.invoice", context.tenant.id,
          payload_map: %{
            "source_id" => invoice.source_id,
            "source_system" => invoice.source_system,
            "connection_id" => invoice.connection_id,
            "currency" => "USD",
            "total_amount" => "101",
            "balance_due" => "101",
            "amount_paid" => "0"
          }
        )
      end)

    assert_receive :invoice_successor_started, 5_000
    assert Task.yield(successor, 100) == nil
    send(holder.pid, :release_invoice_head)
    assert :ok = Task.await(holder, 5_000)
    assert {:ok, _version} = Task.await(successor, 5_000)
  end

  @tag :production_shaped
  test "concurrent semantic mutations on one exact base serialize to one winner and one stale rejection",
       context do
    base_payload = payload(context.connection.id)
    created = process!(context, base_payload, event(context.context, 1, "base"))
    base = TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)
    :ok = Sandbox.checkin(Repo)

    attempts =
      [{"concurrent-complete", :complete}, {"concurrent-void", :void}]
      |> Enum.map(fn {key, action} ->
        mutation_context = mutation_context(context.tenant.id, key)
        mutation_event = event(mutation_context, 1, key, base)

        Task.async(fn ->
          PaymentWorkflow.process(
            context.tenant,
            base_payload,
            mutation_context: mutation_context,
            mutation_event: mutation_event,
            finalize_mutation_group?: true,
            quarantine?: false,
            semantic_action: action
          )
        end)
      end)
      |> Task.await_many(15_000)

    assert Enum.count(attempts, &match?({:ok, _result}, &1)) == 1
    assert Enum.count(attempts, &match?({:error, _reason}, &1)) == 1

    rejected = Enum.find(attempts, &match?({:error, _reason}, &1))
    assert inspect(rejected) =~ "stale_expected_base"
    assert count(CanonicalVersion, context.tenant.id, created.document_id) == 2
    assert count(CanonicalMutation, context.tenant.id, created.document_id) == 3

    assert CanonicalMutation
           |> where(
             [mutation],
             mutation.tenant_id == ^context.tenant.id and
               mutation.document_id == ^created.document_id and
               mutation.outcome == :rejected
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 1
  end

  test "account UUID without a display code and authenticated dependencies are stored reciprocally",
       context do
    account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: context.tenant.id,
          source_system: "manual",
          source_id: "payment-cash-#{System.unique_integer([:positive])}",
          name: "Payment Cash Without Code",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} = Repo.update_all(where(Account, id: ^account.id), set: [code: nil])
    end)

    account = TenantRecords.get!(context.tenant.id, Account, account.id)
    assert account.code == nil

    payment_payload =
      context.connection.id
      |> payload()
      |> Map.put("deposit_to_account_id", account.id)
      |> Map.put("deposit_to_account_code", nil)
      |> Map.put("metadata", %{"empty" => %{}, "amount_hint" => "100.00"})

    result = process!(context, payment_payload, event(context.context, 1, "account"))
    payment = TenantRecords.get!(context.tenant.id, Payment, result.document_id)
    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id)
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)

    assert payment.deposit_account_id == account.id
    assert version.payload["deposit_to_account_id"] == account.id
    assert mutation.command["payload"]["deposit_to_account_id"] == account.id
    assert mutation.command["entity_reads"] == mutation.read_set["entity_reads"]
    assert mutation.command["dependency_digest"] == mutation.read_set["dependency_digest"]
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]
    assert HookExecutionEvidence.authenticates_stored?(mutation.command, mutation.read_set, 1)

    assert [%{"entity" => "account", "id" => account_id, "tenant_id" => tenant_id}] =
             mutation.read_set["entity_reads"]["accounts"]

    assert account_id == account.id
    assert tenant_id == context.tenant.id

    tampered_read_set =
      put_in(
        mutation.read_set,
        ["entity_reads", "accounts", Access.at(0), "id"],
        Ecto.UUID.generate()
      )

    tampered_command =
      put_in(
        mutation.command,
        ["entity_reads", "accounts", Access.at(0), "id"],
        Ecto.UUID.generate()
      )

    assert {:unsupported, "payment_dependency_digest_invalid"} =
             PaymentCodec.classify(tampered_command)

    refute mutation.command["entity_reads"] == tampered_read_set["entity_reads"]

    assert_raise Postgrex.Error, ~r/Mutation provenance records are immutable/, fn ->
      Repo.with_tenant(context.tenant.id, fn ->
        CanonicalMutation
        |> where([stored], stored.id == ^mutation.id)
        |> Repo.update_all(set: [read_set: tampered_read_set])
      end)
    end
  end

  test "policy enqueue failure rolls back the document, version, mutation, job, and group",
       context do
    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        payload(context.connection.id),
        trusted_opts(context.context, event(context.context, 1, "rollback")) ++
          [policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end]
      ),
      "injected_failure"
    )

    assert TenantRecords.count(context.tenant.id, Payment) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
    assert policy_jobs(MapSet.new()) == []
  end

  test "complete, payout correction, and void use explicit lifecycle operations exactly once",
       context do
    base_payload = payload(context.connection.id)
    created = process!(context, base_payload, event(context.context, 1, "create"))

    version1 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

    completed =
      process!(
        context,
        base_payload,
        event(context.context, 2, "complete", version1),
        semantic_action: :complete
      )

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, completed.document_version_id)

    mutation2 = TenantRecords.get!(context.tenant.id, CanonicalMutation, completed.mutation_id)
    assert version2.payload["status"] == "completed"
    assert mutation2.operation == :patch
    assert mutation2.command["semantic_action"] == "complete"
    assert mutation2.command_codec_version == 3

    assert mutation2.command["hook_execution"]["selection"]["execution_surface"] ==
             "not_hook_capable"

    payout_payload = Map.put(base_payload, "settlement_payout_id", "payout-1")

    linked =
      process!(
        context,
        payout_payload,
        event(context.context, 3, "payout", version2),
        semantic_action: :link_to_payout
      )

    version3 = TenantRecords.get!(context.tenant.id, CanonicalVersion, linked.document_version_id)
    mutation3 = TenantRecords.get!(context.tenant.id, CanonicalMutation, linked.mutation_id)
    assert version3.version_type == :correction
    assert version3.payload["settlement_payout_id"] == "payout-1"
    assert mutation3.operation == :correct

    superseded_job = %Oban.Job{
      args: %{
        "tenant_id" => context.tenant.id,
        "version_id" => version2.id,
        "mutation_id" => version2.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(superseded_job)
    assert :ok = RunPoliciesWorker.perform(superseded_job)

    assert PolicyRun
           |> where(
             [run],
             run.tenant_id == ^context.tenant.id and
               run.canonical_document_version_id == ^version2.id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 0

    assert JournalEntry
           |> where(
             [entry],
             entry.tenant_id == ^context.tenant.id and
               entry.canonical_document_id == ^created.document_id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 0

    current_job = %Oban.Job{
      args: %{
        "tenant_id" => context.tenant.id,
        "version_id" => version3.id,
        "mutation_id" => version3.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(current_job)
    assert :ok = RunPoliciesWorker.perform(current_job)

    assert PolicyRun
           |> where(
             [run],
             run.tenant_id == ^context.tenant.id and
               run.canonical_document_version_id == ^version3.id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 1

    original_entry =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^context.tenant.id and
          entry.canonical_document_version_id == ^version3.id
      )
      |> then(&TenantRecords.one!(context.tenant.id, &1))

    assert original_entry.status == :posted

    voided =
      process!(
        context,
        payout_payload,
        event(context.context, 4, "void", version3),
        semantic_action: :void
      )

    version4 = TenantRecords.get!(context.tenant.id, CanonicalVersion, voided.document_version_id)
    mutation4 = TenantRecords.get!(context.tenant.id, CanonicalMutation, voided.mutation_id)
    assert version4.version_type == :tombstone
    assert version4.payload["status"] == "void"
    assert mutation4.operation == :void
    assert mutation4.command_codec_version == 4

    retry =
      process!(
        context,
        payout_payload,
        event(context.context, 4, "void", version3),
        semantic_action: :void
      )

    assert retry.mutation_id == mutation4.id
    assert retry.document_version_id == version4.id

    version_ids = MapSet.new([version1.id, version2.id, version3.id, version4.id])
    assert count(CanonicalVersion, context.tenant.id, created.document_id) == 4
    assert count(CanonicalMutation, context.tenant.id, created.document_id) == 4
    assert length(policy_jobs(version_ids)) == 4

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        payout_payload,
        trusted_opts(context.context, event(context.context, 5, "complete-void", version4)) ++
          [semantic_action: :complete]
      ),
      "cannot complete a void payment"
    )

    destroy_context = mutation_context(context.tenant.id, "destroy")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        payout_payload,
        trusted_opts(
          destroy_context,
          event(destroy_context, 1, "destroy", version4)
        ) ++ [semantic_action: :destroy]
      ),
      "payment_physical_destroy_forbidden"
    )

    tombstone_job = %Oban.Job{
      args: %{
        "tenant_id" => context.tenant.id,
        "version_id" => version4.id,
        "mutation_id" => version4.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(tombstone_job)
    assert :ok = RunPoliciesWorker.perform(tombstone_job)
    assert :ok = RunPoliciesWorker.perform(superseded_job)
    assert :ok = RunPoliciesWorker.perform(current_job)

    document_entries =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^context.tenant.id and
          entry.canonical_document_id == ^created.document_id
      )
      |> then(&TenantRecords.all(context.tenant.id, &1))

    assert TenantRecords.get!(context.tenant.id, JournalEntry, original_entry.id).status ==
             :reversed

    assert length(document_entries) == 2

    assert [%JournalEntry{reverses_entry_id: reversal_target, status: :posted}] =
             Enum.filter(document_entries, & &1.reverses_entry_id)

    assert reversal_target == original_entry.id
  end

  test "failed and refunded are replacement states and cannot be completed", context do
    base_payload = payload(context.connection.id)
    created = process!(context, base_payload, event(context.context, 1, "create"))

    version1 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

    failed_payload = Map.put(base_payload, "status", "failed")
    failed = process!(context, failed_payload, event(context.context, 2, "failed", version1))
    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, failed.document_version_id)
    failed_mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, failed.mutation_id)

    assert version2.payload["status"] == "failed"
    assert failed_mutation.operation == :replace
    refute Map.has_key?(failed_mutation.command, "semantic_action")

    refunded_payload = Map.put(base_payload, "status", "refunded")

    refunded =
      process!(context, refunded_payload, event(context.context, 3, "refunded", version2))

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, refunded.document_version_id)

    assert version3.payload["status"] == "refunded"

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        refunded_payload,
        trusted_opts(context.context, event(context.context, 4, "complete", version3)) ++
          [semantic_action: :complete]
      ),
      "cannot complete a refunded payment"
    )
  end

  test "allocation identity is immutable and order-insensitive without applying invoice balances",
       context do
    invoice1 = invoice!(context, "allocation-invoice-1")
    invoice2 = invoice!(context, "allocation-invoice-2")

    allocations = [
      allocation("allocation-b", invoice2.id, "40.00"),
      allocation("allocation-a", invoice1.id, "60.00")
    ]

    payment_payload =
      context.connection.id
      |> payload()
      |> Map.put("allocations", allocations)

    event1 = event(context.context, 1, "allocations")
    created = process!(context, payment_payload, event1)
    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, created.mutation_id)

    assert Enum.map(version.payload["allocations"], & &1["allocation_id"]) == [
             "allocation-a",
             "allocation-b"
           ]

    assert Enum.map(mutation.write_set["allocations"], & &1["allocation_id"]) == [
             "allocation-a",
             "allocation-b"
           ]

    assert Enum.map(mutation.read_set["entity_reads"]["invoices"], & &1["id"]) ==
             Enum.sort([invoice1.id, invoice2.id])

    retry =
      process!(
        context,
        Map.put(payment_payload, "allocations", Enum.reverse(allocations)),
        event1
      )

    assert retry.mutation_id == mutation.id
    assert retry.document_version_id == version.id

    assert TenantRecords.get!(context.tenant.id, Invoice, invoice1.id).amount_paid ==
             invoice1.amount_paid

    assert TenantRecords.get!(context.tenant.id, Invoice, invoice1.id).balance_due ==
             invoice1.balance_due

    assert TenantRecords.get!(context.tenant.id, Invoice, invoice2.id).amount_paid ==
             invoice2.amount_paid

    assert TenantRecords.get!(context.tenant.id, Invoice, invoice2.id).balance_due ==
             invoice2.balance_due

    duplicate_payload =
      context.connection.id
      |> payload()
      |> Map.put("allocations", [
        allocation("duplicate", invoice1.id, "50.00"),
        allocation("duplicate", invoice2.id, "50.00")
      ])

    duplicate_context = mutation_context(context.tenant.id, "duplicate-allocation")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        duplicate_payload,
        trusted_opts(duplicate_context, event(duplicate_context, 1, "duplicate"))
      ),
      "payment_allocation_id_duplicate"
    )

    missing_id_payload =
      context.connection.id
      |> payload()
      |> Map.put("allocations", [
        Map.delete(allocation("missing", invoice1.id, "100.00"), "allocation_id")
      ])

    missing_context = mutation_context(context.tenant.id, "missing-allocation")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        missing_id_payload,
        trusted_opts(missing_context, event(missing_context, 1, "missing"))
      ),
      "payment_allocation_id_required"
    )

    conflicting_payload =
      context.connection.id
      |> payload()
      |> Map.put("invoice_id", invoice1.id)
      |> Map.put("allocations", [allocation("allocation-conflict", invoice2.id, "100.00")])

    conflicting_context = mutation_context(context.tenant.id, "allocation-invoice-conflict")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        conflicting_payload,
        trusted_opts(
          conflicting_context,
          event(conflicting_context, 1, "allocation-invoice-conflict")
        )
      ),
      "payment_allocation_invoice_reference_conflict"
    )
  end

  test "operational-adjustment account UUIDs authenticate without account codes", context do
    invoice = invoice!(context, "adjustment-invoice")
    account = account!(context, "adjustment-account")
    uppercase_account_id = String.upcase(account.id)

    adjustment_payload =
      context.connection.id
      |> payload()
      |> Map.put("allocations", [
        allocation("adjustment-allocation", invoice.id, "100.00")
        |> Map.put("operational_adjustments", [
          operational_adjustment(uppercase_account_id)
        ])
      ])

    result = process!(context, adjustment_payload, event(context.context, 1, "adjustment"))
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)

    assert [%{"id" => account_id}] = mutation.read_set["entity_reads"]["accounts"]
    assert account_id == account.id

    missing_account_payload =
      adjustment_payload
      |> Map.put("payment_id", "payment-missing-adjustment-account")
      |> Map.put("source_id", "payment-missing-adjustment-account")
      |> update_in(
        ["allocations", Access.at(0), "operational_adjustments", Access.at(0), "account_id"],
        fn _account_id -> Ecto.UUID.generate() end
      )

    missing_context = mutation_context(context.tenant.id, "missing-adjustment-account")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        missing_account_payload,
        trusted_opts(
          missing_context,
          event(missing_context, 1, "missing-adjustment-account")
        )
      ),
      "payment_account_dependency_invalid"
    )
  end

  test "legacy payment type requires the authenticated append-only transition", context do
    legacy_payload =
      context.connection.id
      |> payload()
      |> Map.put("occurred_at", @accepted_at)

    assert {:ok, legacy_result} =
             Reactor.run(PaymentReactor, %{tenant: context.tenant, payload: legacy_payload})

    legacy =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy_result.document_version_id)

    original = immutable_version_evidence(legacy)
    assert legacy.document_type == "payment"

    blocked_context = mutation_context(context.tenant.id, "blocked-transition")

    assert_processing_error(
      PaymentWorkflow.process(
        context.tenant,
        Map.put(legacy_payload, "amount", "125.00"),
        trusted_opts(blocked_context, event(blocked_context, 1, "blocked", legacy))
      ),
      "resource_document_type_transition_required"
    )

    transition_context = mutation_context(context.tenant.id, "type-transition")

    assert {:ok, transition_event} =
             DocumentTypeTransition.event_context(
               transition_context,
               legacy.document_id,
               "payment",
               "transition"
             )

    assert {:ok, transition} =
             DocumentTypeTransition.transition(
               context.tenant,
               legacy.document_id,
               "payment",
               transition_context,
               transition_event,
               finalize_group?: false
             )

    assert immutable_version_evidence(
             TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
           ) == original

    refute TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id).latest
    assert transition.version.document_type == "finance.payment"
    assert transition.version.parent_version_id == legacy.id
    assert transition.version.payload == legacy.payload
    assert transition.version.payload_hash == legacy.payload_hash
    assert transition.mutation.operation == :document_type_transition

    updated =
      process!(
        %{context | context: transition_context},
        Map.put(legacy_payload, "amount", "125.00"),
        event(transition_context, 2, "update", transition.version)
      )

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, updated.document_version_id)

    assert version3.document_type == "finance.payment"
    assert version3.parent_version_id == transition.version.id

    assert immutable_version_evidence(
             TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
           ) == original
  end

  defp process!(context, payment_payload, mutation_event, opts \\ []) do
    assert {:ok, result} =
             PaymentWorkflow.process(
               context.tenant,
               payment_payload,
               trusted_opts(context.context, mutation_event) ++ opts
             )

    result
  end

  defp trusted_opts(context, mutation_event) do
    [
      mutation_context: context,
      mutation_event: mutation_event,
      finalize_mutation_group?: false,
      quarantine?: false
    ]
  end

  defp mutation_context(tenant_id, key) do
    MutationContext.for_system(tenant_id,
      executor_id: "payment-resource-writer-test",
      executor_version: "v1",
      executor_digest: String.duplicate("a", 64),
      idempotency_scope: "payment-resource-writer-test:#{key}",
      idempotency_key: Ecto.UUID.generate(),
      accepted_at: @accepted_at
    )
  end

  defp event(context, ordinal, key, base \\ nil) do
    opts = [
      event_idempotency_scope: "#{context.idempotency_scope}:payment",
      group_ordinal: ordinal,
      event_idempotency_key: key,
      accepted_at: @accepted_at
    ]

    opts =
      if base do
        Keyword.merge(opts,
          expected_base_version_id: base.id,
          expected_base_content_hash:
            base.canonical_content_hash || PaymentCodec.content_hash(base)
        )
      else
        opts
      end

    MutationEventContext.new!(context, opts)
  end

  defp payload(connection_id) do
    source_id = "payment-#{System.unique_integer([:positive])}"

    %{
      "payment_id" => source_id,
      "source_id" => source_id,
      "source_system" => "test",
      "connection_id" => connection_id,
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "pending",
      "payment_method" => "card",
      "metadata" => %{}
    }
  end

  defp allocation(allocation_id, invoice_id, amount) do
    %{
      "allocation_id" => allocation_id,
      "invoice_id" => invoice_id,
      "amount" => amount,
      "operational_adjustments" => []
    }
  end

  defp operational_adjustment(account_id) do
    %{
      "type" => "fee",
      "account_id" => account_id,
      "side" => "debit",
      "transaction_amount" => "1",
      "transaction_currency" => "USD",
      "functional_amount" => "1",
      "exchange_rate" => "1",
      "exchange_rate_date" => "2026-07-26",
      "exchange_rate_source" => "accepted_input"
    }
  end

  defp account!(context, source_id) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: context.tenant.id,
        source_system: "manual",
        source_id: "#{source_id}-#{System.unique_integer([:positive])}",
        name: "Payment dependency account",
        type: "asset",
        sub_type: "bank",
        active: true
      },
      tenant: context.tenant.id,
      authorize?: false
    )
  end

  defp invoice!(context, source_id) do
    invoice =
      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: context.tenant.id,
        connection_id: context.connection.id,
        source_system: "test",
        source_id: "#{source_id}-#{System.unique_integer([:positive])}",
        document_type: "finance.invoice",
        document_number: source_id,
        approval_status: :draft,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        balance_due: Decimal.new("100.00"),
        amount_paid: Decimal.new("0"),
        document_date: ~D[2026-07-26],
        effective_date: ~D[2026-07-26],
        recorded_at: @accepted_at
      })
      |> Ash.create!(tenant: context.tenant.id, authorize?: false)

    {:ok, _version} =
      Versioning.create_version(invoice, "finance.invoice", context.tenant.id,
        payload_map: %{
          "source_id" => invoice.source_id,
          "source_system" => invoice.source_system,
          "connection_id" => invoice.connection_id,
          "currency" => "USD",
          "total_amount" => "100",
          "balance_due" => "100",
          "amount_paid" => "0"
        }
      )

    invoice
  end

  defp count(resource, tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(resource, document_id: ^document_id))
  end

  defp assert_processing_error(result, reason) do
    assert {:error, {:processing_failed, detail}} = result
    assert inspect(detail) =~ reason
  end

  defp immutable_version_evidence(version) do
    Map.take(version, [
      :id,
      :tenant_id,
      :document_id,
      :document_type,
      :payload_hash,
      :canonical_content_hash,
      :canonical_content_hash_version,
      :mutation_id,
      :parent_version_id,
      :version_sequence,
      :payload,
      :inserted_at
    ])
  end

  defp policy_jobs(version_ids) do
    all_enqueued(worker: RunPoliciesWorker)
    |> Enum.filter(&MapSet.member?(version_ids, &1.args["version_id"]))
  end
end
