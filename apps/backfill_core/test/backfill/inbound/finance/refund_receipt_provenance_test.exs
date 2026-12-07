# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.RefundReceiptProvenanceTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query
  import Backfill.FinanceFixtures, only: [create_sales_receipt!: 2]

  alias Backfill.{Actor, Domains.Ledger}
  alias Backfill.Inbound.Finance.{RefundReceiptReactor, RefundReceiptWorkflow}
  alias Backfill.Policies.Engine

  alias Backfill.Provenance.{
    CanonicalContent,
    MutationContext,
    MutationEventContext,
    StoredIntegrity
  }

  alias Backfill.Provenance.Specs.RefundReceipt, as: RefundReceiptSpec
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentEdge,
    DocumentLine,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Account, JournalEntry, RefundReceipt}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.RunPoliciesWorker
  alias Ecto.Adapters.SQL.Sandbox
  alias Reactor

  @accepted_at ~U[2026-07-28 08:09:10.123456Z]

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)
    tenant = TenantsFixtures.committed_tenant_fixture(%{with_default_chart: true})

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "refund-receipt-provenance-#{System.unique_integer([:positive])}",
          label: "Refund Receipt Provenance",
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
          source_id: "refund-cash-#{System.unique_integer([:positive])}",
          name: "Refund Cash Without Code",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    Repo.with_tenant(tenant.id, fn ->
      assert {1, _} =
               Account
               |> where([stored], stored.id == ^account.id)
               |> Repo.update_all(set: [code: nil])
    end)

    context = mutation_context(tenant.id, "refund-receipt-resource-writer-test")

    %{tenant: tenant, connection: connection, account: account, context: context}
  end

  test "create, retry, no-op, and A-B-A retain reciprocal exact-base occurrences", context do
    a = payload(context.connection.id, context.account.id)
    first = process!(context, a, event(context.context, 1, "create"))
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)

    assert version1.document_type == RefundReceiptSpec.document_type()
    assert version1.mutation_id == mutation1.id
    assert mutation1.result_version_id == version1.id
    assert mutation1.result_content_hash == version1.canonical_content_hash
    assert mutation1.command_codec_version == 1
    assert mutation1.operation == :create
    assert mutation1.command["dependency_digest"] == mutation1.read_set["dependency_digest"]

    retry = process!(context, a, event(context.context, 1, "create"))
    assert retry.mutation_id == mutation1.id
    assert retry.document_version_id == version1.id

    equal = process!(context, a, event(context.context, 2, "equal", version1))
    assert equal.mutation_outcome == :no_op
    assert equal.document_version_id == version1.id

    assert TenantRecords.get!(context.tenant.id, CanonicalMutation, equal.mutation_id).result_version_id ==
             nil

    b =
      a
      |> Map.put("total_amount", "125.00")
      |> Map.put("subtotal", "125.00")
      |> put_in(["lines", Access.at(0), "amount"], "125.00")
      |> put_in(["lines", Access.at(0), "unit_amount"], "125.00")
      |> put_in(["lines", Access.at(0), "taxable_amount"], "125.00")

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
    assert count(DocumentLine, context.tenant.id, first.document_id) == 3
    assert length(policy_jobs(MapSet.new([version1.id, version2.id, version3.id]))) == 3

    assert {:ok, %{version: ^version3}} =
             StoredIntegrity.current_head(
               context.tenant.id,
               first.document_id,
               [RefundReceiptSpec.document_type()]
             )
  end

  test "complete, void, and delete append semantic versions and retain the resource", context do
    pending = payload(context.connection.id, context.account.id, %{"status" => "pending"})
    first = process!(context, pending, event(context.context, 1, "create"))
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    receipt = TenantRecords.get!(context.tenant.id, RefundReceipt, first.document_id)

    complete_payload = Map.put(pending, "status", "succeeded")

    completed =
      process!(
        context,
        complete_payload,
        event(context.context, 2, "complete", version1),
        semantic_action: :complete,
        command_action: :update
      )

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, completed.document_version_id)

    mutation2 = TenantRecords.get!(context.tenant.id, CanonicalMutation, completed.mutation_id)
    assert mutation2.operation == :patch
    assert mutation2.command["semantic_action"] == "complete"
    assert TenantRecords.get!(context.tenant.id, RefundReceipt, receipt.id).status == :succeeded

    assert {:ok, [completed_policy]} = Engine.run_for_canonical(version2)
    assert {:ok, completed_run} = completed_policy

    void_payload = Map.put(complete_payload, "status", "canceled")

    voided =
      process!(
        context,
        void_payload,
        event(context.context, 3, "void", version2),
        semantic_action: :void,
        command_action: :update
      )

    tombstone =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, voided.document_version_id)

    void_mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, voided.mutation_id)
    assert tombstone.version_type == :tombstone
    assert void_mutation.operation == :void
    assert TenantRecords.get!(context.tenant.id, RefundReceipt, receipt.id).status == :canceled
    assert count(CanonicalVersion, context.tenant.id, receipt.id) == 3
    assert {:ok, {:tombstone_reversed, 1}} = Engine.run_for_canonical(tombstone)

    assert TenantRecords.get!(context.tenant.id, JournalEntry, completed_run.journal_entry_id).status ==
             :reversed

    assert %JournalEntry{status: :posted} =
             TenantRecords.one!(
               context.tenant.id,
               where(
                 JournalEntry,
                 [entry],
                 entry.reverses_entry_id == ^completed_run.journal_entry_id
               )
             )

    second_context = mutation_context(context.tenant.id, "refund-receipt-delete-test")
    second_payload = payload(context.connection.id, context.account.id)

    created =
      process!(
        %{context | context: second_context},
        second_payload,
        event(second_context, 1, "create")
      )

    base = TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)
    delete_payload = Map.put(second_payload, "status", "canceled")

    deleted =
      process!(
        %{context | context: second_context},
        delete_payload,
        event(second_context, 2, "delete", base),
        semantic_action: :delete,
        command_action: :update
      )

    delete_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, deleted.document_version_id)

    delete_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, deleted.mutation_id)

    assert delete_version.version_type == :tombstone
    assert delete_mutation.operation == :tombstone

    assert TenantRecords.get!(context.tenant.id, RefundReceipt, created.document_id).status ==
             :canceled
  end

  test "policy dispatch and journal effects are exactly once per accepted version", context do
    receipt_payload = payload(context.connection.id, context.account.id)
    result = process!(context, receipt_payload, event(context.context, 1, "create"))
    [job] = policy_jobs(MapSet.new([result.document_version_id]))

    assert :ok = RunPoliciesWorker.perform(job)
    assert :ok = RunPoliciesWorker.perform(job)

    policy_runs =
      TenantRecords.all(
        context.tenant.id,
        Backfill.Resources.PolicyRun
        |> where(
          [run],
          run.canonical_document_version_id == ^result.document_version_id
        )
      )

    assert [_run] = policy_runs

    journal_entries =
      TenantRecords.all(
        context.tenant.id,
        JournalEntry
        |> where(
          [entry],
          entry.canonical_document_id == ^result.document_id
        )
      )

    assert [_journal_entry] = journal_entries
  end

  test "policy failure rolls back root, version, lines, mutation, job, and group", context do
    receipt_payload = payload(context.connection.id, context.account.id)

    assert_processing_error(
      RefundReceiptWorkflow.process(
        context.tenant,
        receipt_payload,
        trusted_opts(context.context, event(context.context, 1, "rollback")) ++
          [policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end]
      ),
      "injected_failure"
    )

    assert TenantRecords.count(
             context.tenant.id,
             where(RefundReceipt, source_id: ^receipt_payload["source_id"])
           ) == 0

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, DocumentLine) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
    assert policy_jobs(MapSet.new()) == []
  end

  test "UI source receipt link is authenticated, reciprocal, atomic, and exactly once", context do
    source =
      create_sales_receipt!(
        %{
          tenant_id: context.tenant.id,
          source_system: "manual",
          source_id: "source-sale-#{System.unique_integer([:positive])}",
          document_type: "finance.sales_receipt.manual",
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          receipt_date: ~D[2026-07-28],
          approval_status: :approved
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    actor =
      Actor.new(
        %{id: Ecto.UUID.generate()},
        context.tenant,
        %{id: Ecto.UUID.generate(), role: :admin},
        is_system_admin: true
      )

    command_key = Ecto.UUID.generate()

    provenance = [
      surface: :ui,
      action: :create,
      idempotency_key: command_key,
      correlation_id: command_key,
      executor_id: "RefundReceipt source link test"
    ]

    receipt_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("source_metadata", %{
        "origin_document_id" => source.id,
        "origin_document_type" => "sales_receipt"
      })

    assert {:ok, result} =
             RefundReceiptWorkflow.process(
               context.tenant,
               receipt_payload,
               actor: actor,
               actor_provenance: provenance,
               quarantine?: false
             )

    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)

    edge =
      TenantRecords.one!(
        context.tenant.id,
        DocumentEdge
        |> where(
          [edge],
          edge.source_document_id == ^result.document_id and
            edge.target_document_id == ^source.id and
            edge.edge_type == :refunds
        )
      )

    assert mutation.command["source_link_evidence"]["state"]["source_document_id"] == source.id
    assert edge.metadata["root_mutation_id"] == mutation.id
    assert edge.metadata["root_version_id"] == result.document_version_id

    assert edge.metadata["source_link_digest"] ==
             mutation.command["source_link_evidence"]["digest"]

    assert {:ok, retry} =
             RefundReceiptWorkflow.process(
               context.tenant,
               receipt_payload,
               actor: actor,
               actor_provenance: provenance,
               quarantine?: false
             )

    assert retry.mutation_id == result.mutation_id
    assert retry.document_version_id == result.document_version_id

    assert TenantRecords.count(
             context.tenant.id,
             from(stored in DocumentEdge,
               where:
                 stored.source_document_id == ^result.document_id and
                   stored.edge_type == :refunds
             )
           ) == 1
  end

  test "UI source receipt link failure rolls back every root effect", context do
    actor =
      Actor.new(
        %{id: Ecto.UUID.generate()},
        context.tenant,
        %{id: Ecto.UUID.generate(), role: :admin},
        is_system_admin: true
      )

    receipt_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("source_metadata", %{
        "origin_document_id" => Ecto.UUID.generate(),
        "origin_document_type" => "sales_receipt"
      })

    command_key = Ecto.UUID.generate()

    assert_processing_error(
      RefundReceiptWorkflow.process(
        context.tenant,
        receipt_payload,
        actor: actor,
        actor_provenance: [
          surface: :ui,
          action: :create,
          idempotency_key: command_key,
          correlation_id: command_key,
          executor_id: "RefundReceipt source link rollback test"
        ],
        quarantine?: false
      ),
      "refund_receipt_source_sales_receipt_missing"
    )

    assert TenantRecords.count(
             context.tenant.id,
             where(RefundReceipt, source_id: ^receipt_payload["source_id"])
           ) == 0

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, DocumentLine) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
  end

  test "authenticated update transitions legacy refund_receipt history append-only and retries",
       context do
    receipt_payload = payload(context.connection.id, context.account.id)

    assert {:ok, legacy_result} =
             Reactor.run(RefundReceiptReactor, %{
               tenant: context.tenant,
               payload: receipt_payload
             })

    receipt = TenantRecords.get!(context.tenant.id, RefundReceipt, legacy_result.document_id)

    legacy =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy_result.document_version_id)

    assert legacy.document_type == "refund_receipt"
    original = immutable_version_evidence(legacy)
    policy_count = length(policy_jobs(MapSet.new([legacy.id])))

    actor =
      Actor.for_api_client(context.tenant,
        scopes: ["finance:read", "finance:write"],
        api_client_id: Ecto.UUID.generate(),
        api_client_name: "RefundReceipt transition test"
      )

    command_key = Ecto.UUID.generate()

    provenance = [
      surface: :api,
      action: :update,
      target_document_id: receipt.id,
      idempotency_key: command_key,
      correlation_id: command_key,
      executor_id: "RefundReceipt transition test"
    ]

    updated_payload = Map.put(receipt_payload, "memo", "after transition")

    assert {:ok, updated} =
             RefundReceiptWorkflow.process(
               context.tenant,
               updated_payload,
               actor: actor,
               actor_provenance: provenance,
               quarantine?: false
             )

    versions =
      TenantRecords.all(
        context.tenant.id,
        CanonicalVersion
        |> where(
          [version],
          version.document_id == ^receipt.id
        )
        |> order_by([version], asc: version.version_sequence)
      )

    assert [stored_legacy, transition, version3] = versions

    transition_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, transition.mutation_id)

    writer_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, version3.mutation_id)

    assert stored_legacy.id == legacy.id
    assert immutable_version_evidence(stored_legacy) == original
    refute stored_legacy.latest
    assert transition.document_type == RefundReceiptSpec.document_type()
    assert transition.parent_version_id == legacy.id
    assert transition.payload == legacy.payload
    assert transition.payload_hash == legacy.payload_hash
    assert transition_mutation.expected_base_version_id == legacy.id
    assert transition_mutation.result_version_id == transition.id
    assert transition_mutation.operation == :document_type_transition
    assert version3.id == updated.document_version_id
    assert version3.document_type == RefundReceiptSpec.document_type()
    assert version3.parent_version_id == transition.id
    assert writer_mutation.expected_base_version_id == transition.id
    assert writer_mutation.result_version_id == version3.id
    assert writer_mutation.operation == :replace

    assert length(policy_jobs(MapSet.new([legacy.id, transition.id, version3.id]))) ==
             policy_count + 1

    assert {:ok, retry} =
             RefundReceiptWorkflow.process(
               context.tenant,
               updated_payload,
               actor: actor,
               actor_provenance: provenance,
               quarantine?: false
             )

    assert retry.mutation_id == updated.mutation_id
    assert retry.document_version_id == updated.document_version_id
    assert count(CanonicalVersion, context.tenant.id, receipt.id) == 3
    assert count(CanonicalMutation, context.tenant.id, receipt.id) == 2

    assert immutable_version_evidence(
             TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
           ) == original
  end

  test "accepted authenticated update retries after a later lifecycle transition", context do
    actor =
      Actor.for_api_client(context.tenant,
        scopes: ["finance:read", "finance:write"],
        api_client_id: Ecto.UUID.generate(),
        api_client_name: "RefundReceipt retry test"
      )

    pending = payload(context.connection.id, context.account.id, %{"status" => "pending"})
    create_key = Ecto.UUID.generate()

    assert {:ok, created} =
             RefundReceiptWorkflow.process(
               context.tenant,
               pending,
               actor: actor,
               actor_provenance: [
                 surface: :api,
                 action: :create,
                 idempotency_key: create_key,
                 correlation_id: create_key,
                 executor_id: "RefundReceipt retry test"
               ],
               quarantine?: false
             )

    created_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

    update_key = Ecto.UUID.generate()

    updated_payload =
      created_version.payload
      |> Map.put("refund_id", created_version.payload["source_id"])
      |> Map.put("memo", "accepted before lifecycle transition")

    assert {:ok, updated} =
             RefundReceiptWorkflow.process(
               context.tenant,
               updated_payload,
               actor: actor,
               actor_provenance: [
                 surface: :api,
                 action: :update,
                 target_document_id: created.document_id,
                 idempotency_key: update_key,
                 correlation_id: update_key,
                 executor_id: "RefundReceipt retry test"
               ],
               quarantine?: false
             )

    receipt = TenantRecords.get!(context.tenant.id, RefundReceipt, created.document_id)
    complete_key = Ecto.UUID.generate()

    assert {:ok, completed} =
             RefundReceiptWorkflow.perform_action(
               context.tenant,
               receipt,
               :complete,
               actor: actor,
               actor_provenance: [
                 surface: :api,
                 action: :complete,
                 target_document_id: receipt.id,
                 idempotency_key: complete_key,
                 correlation_id: complete_key,
                 executor_id: "RefundReceipt retry test"
               ]
             )

    assert completed.status == :succeeded

    assert {:ok, retry} =
             RefundReceiptWorkflow.process(
               context.tenant,
               updated_payload,
               actor: actor,
               actor_provenance: [
                 surface: :api,
                 action: :update,
                 target_document_id: created.document_id,
                 idempotency_key: update_key,
                 correlation_id: update_key,
                 executor_id: "RefundReceipt retry test"
               ],
               quarantine?: false
             )

    assert retry.mutation_id == updated.mutation_id
    assert retry.document_version_id == updated.document_version_id

    assert TenantRecords.get!(context.tenant.id, RefundReceipt, created.document_id).status ==
             :succeeded

    assert count(CanonicalVersion, context.tenant.id, created.document_id) == 3
    assert count(CanonicalMutation, context.tenant.id, created.document_id) == 3
  end

  defp process!(context, payload, event, opts \\ []) do
    assert {:ok, result} =
             RefundReceiptWorkflow.process(
               context.tenant,
               payload,
               trusted_opts(context.context, event) ++ opts
             )

    result
  end

  defp trusted_opts(context, event) do
    [
      mutation_context: context,
      mutation_event: event,
      finalize_mutation_group?: false,
      quarantine?: false
    ]
  end

  defp event(context, ordinal, key, base \\ nil) do
    opts = [
      accepted_at: context.accepted_at,
      event_idempotency_scope: "#{context.idempotency_scope}:refund_receipt",
      group_ordinal: ordinal,
      event_idempotency_key: key
    ]

    opts =
      if base do
        Keyword.merge(opts,
          expected_base_version_id: base.id,
          expected_base_content_hash:
            base.canonical_content_hash ||
              CanonicalContent.hash(base.document_type, base.payload)
        )
      else
        opts
      end

    MutationEventContext.new!(context, opts)
  end

  defp mutation_context(tenant_id, key) do
    MutationContext.for_system(tenant_id,
      executor_id: key,
      executor_version: "v1",
      executor_digest: String.duplicate("a", 64),
      idempotency_scope: key,
      idempotency_key: Ecto.UUID.generate(),
      accepted_at: @accepted_at
    )
  end

  defp payload(connection_id, account_id, overrides \\ %{}) do
    source_id = "refund-receipt-#{System.unique_integer([:positive])}"

    Map.merge(
      %{
        "refund_id" => source_id,
        "source_id" => source_id,
        "source_system" => "api",
        "connection_id" => connection_id,
        "document_number" => "RR-PROVENANCE",
        "status" => "succeeded",
        "reason" => "requested_by_customer",
        "memo" => "Provenance RefundReceipt",
        "currency" => "USD",
        "total_amount" => "100.00",
        "subtotal" => "100.00",
        "tax_amount" => "0.00",
        "discount_amount" => "0.00",
        "document_date" => "2026-07-28",
        "effective_date" => "2026-07-28",
        "refund_date" => "2026-07-28T00:00:00.000000Z",
        "deposit_to_account_id" => account_id,
        "billing_address" => %{},
        "shipping_address" => %{},
        "dimensions" => %{},
        "source_metadata" => %{},
        "metadata" => %{"business_reference" => "return-1"},
        "lines" => [line("provider-refund-line-1", account_id, "100.00")]
      },
      overrides
    )
  end

  defp line(line_ref, account_id, amount) do
    %{
      "line_key" => line_ref,
      "line_ref" => line_ref,
      "line_type" => "product",
      "description" => "Provenance RefundReceipt",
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
