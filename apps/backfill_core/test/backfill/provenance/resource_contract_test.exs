# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceContractTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Canonical.Expense, as: CanonicalExpense
  alias Backfill.Documents.Hash
  alias Backfill.Documents.Versioning
  alias Backfill.Domains.Platform

  alias Backfill.Provenance.{
    GlMutationRegistry,
    MutationContext,
    MutationEventContext,
    Replayability,
    ResourceCodec,
    ResourceContract,
    ResourcePropagation,
    ResourceWriter,
    ResourceWriterStep
  }

  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Provenance.Specs.Expense, as: ExpenseSpec
  alias Backfill.Provenance.Specs.Payment, as: PaymentSpec
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Expense

  alias Backfill.Testing.Provenance.{
    ContractAdapter,
    ContractCodec,
    ContractReactor,
    ContractSpec,
    DeadMarkerReactor,
    GuardedWriterSpec,
    MiswiredWriterSpec,
    TransformedWriterSpec,
    UnreturnedWriterSpec
  }

  alias Backfill.TenantsFixtures
  alias Backfill.Workers.RunPoliciesWorker

  defmodule InvoiceTransitionSpec do
    @moduledoc false

    def resource_id, do: :invoice
    def document_type, do: "finance.invoice"
  end

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Platform.create_connection!(
        %{
          connector: "test",
          connection_id: "contract_#{System.unique_integer([:positive])}",
          label: "Provenance Contract",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "group claims reject changed correlation identity while holding the group lock", context do
    command_key = Ecto.UUID.generate()

    context_for = fn correlation_id ->
      MutationContext.for_system(context.tenant.id,
        executor_id: "resource-contract-group-claim-test",
        executor_version: "v1",
        executor_digest: String.duplicate("c", 64),
        idempotency_scope: "resource-contract-group-claim-test",
        idempotency_key: command_key,
        correlation_id: correlation_id
      )
    end

    assert {:ok, group} = ResourceWriter.begin_group(context_for.("intent-a"))
    assert group.correlation_id == "intent-a"

    assert {:error, :group_idempotency_conflict} =
             ResourceWriter.begin_group(context_for.("intent-b"))
  end

  test "retired ingress and executor contexts cannot claim groups or persist records", context do
    original = mutation_context(context.tenant.id)
    {canonical, payload} = canonical_payload(context.connection.id)

    for kind <- [:connector, :extension], field <- [:group_kind, :executor_kind] do
      retired = Map.put(original, field, kind)

      assert {:error, :provenance_ingress_not_supported} =
               ResourceWriter.begin_group(retired)

      assert {:error, :provenance_ingress_not_supported} =
               ResourceWriter.persist(
                 ContractSpec,
                 context.tenant,
                 canonical,
                 payload,
                 retired,
                 event(retired, 1, "retired")
               )

      assert {:error, :provenance_ingress_not_supported} =
               ResourceWriter.finalize_group(retired, :committed)
    end

    for resource <- [Expense, CanonicalVersion, CanonicalMutation, LedgerMutationGroup] do
      assert Repo.aggregate(resource, :count, :id) == 0
    end

    refute_enqueued(worker: RunPoliciesWorker)
  end

  test "registered test spec uses the shared kernel and its own operation mapping", context do
    assert :ok = GlMutationRegistry.initialize_provenance_cache!()
    assert GlMutationRegistry.registered_spec?(ContractSpec)
    assert GlMutationRegistry.registered_spec?(CreditMemoSpec)
    assert GlMutationRegistry.registered_spec?(ExpenseSpec)
    assert GlMutationRegistry.registered_spec?(PaymentSpec)
    assert ContractSpec in GlMutationRegistry.provenance_specs()
    assert CreditMemoSpec in GlMutationRegistry.provenance_specs()
    assert ExpenseSpec in GlMutationRegistry.provenance_specs()
    assert PaymentSpec in GlMutationRegistry.provenance_specs()
    assert :ok = ResourceContract.validate_spec(ContractSpec)
    assert :ok = ResourceContract.validate_spec(CreditMemoSpec)
    assert :ok = ResourceContract.validate_spec(ExpenseSpec)
    assert :ok = ResourceContract.validate_spec(PaymentSpec)
    assert ContractAdapter.operation(%{}, nil) == :create
    assert ContractAdapter.operation(%{}, %{}) == :patch

    writer_source =
      __DIR__
      |> Path.join("../../../lib/backfill/provenance/resource_writer.ex")
      |> Path.expand()
      |> File.read!()

    refute writer_source =~ "Expense"
    refute writer_source =~ "ExpenseCodec"
    refute writer_source =~ "expense_"
    refute writer_source =~ "finance.expense"
    assert writer_source =~ "adapter.operation(command, base)"

    {canonical, payload} = canonical_payload(context.connection.id)
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    assert created.version.canonical_content_hash ==
             ContractCodec.content_hash(%{
               document_type: ContractSpec.document_type(),
               payload: created.version.payload
             })

    update_context = mutation_context(context.tenant.id)
    changed_payload = Map.put(payload, "description", "updated")

    assert {:ok, updated} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               changed_payload,
               update_context,
               event(update_context, 1, "update", created.version),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    assert updated.mutation.operation == :patch
    assert updated.version.document_type == ContractSpec.document_type()

    assert ResourceWriter.target_lock_namespace(ExpenseSpec, context.tenant.id) ==
             "finance-expense-target:#{context.tenant.id}"

    assert ResourceWriter.target_lock_namespace(PaymentSpec, context.tenant.id) ==
             "finance-payment-target:#{context.tenant.id}"

    assert ResourceWriter.target_lock_namespace(CreditMemoSpec, context.tenant.id) ==
             "finance-credit_memo-target:#{context.tenant.id}"
  end

  test "missing callbacks and exact identity mismatches fail closed" do
    assert {:error, {:missing_callbacks, String, ResourceCodec, missing}} =
             ResourceContract.validate_callbacks(String, ResourceCodec)

    assert {:authenticated_versions, 0} in missing
    assert {:retry_command!, 3} in missing

    document_mismatch = create_spec("wrong.document", Expense)

    assert {:error,
            {:codec_document_type_mismatch, ^document_mismatch, "wrong.document",
             "test.provenance_resource"}} = ResourceContract.validate_spec(document_mismatch)

    resource_mismatch =
      create_spec("test.provenance_resource", Backfill.Resources.Finance.Invoice)

    assert {:error,
            {:adapter_resource_mismatch, ^resource_mismatch, Backfill.Resources.Finance.Invoice,
             Expense}} = ResourceContract.validate_spec(resource_mismatch)

    invalid_scope = create_spec("test.provenance_resource", Expense, ContractReactor, "")

    assert {:error, {:invalid_event_scope, ^invalid_scope, ""}} =
             ResourceContract.validate_spec(invalid_scope)
  end

  test "retained test codec may truthfully defer Incident Rewind replay" do
    command =
      ContractCodec.build!(
        %{"source_system" => "api", "source_id" => "deferred-replay"},
        nil,
        []
      )

    assert ContractCodec.retained_versions() == [1]
    assert ContractCodec.replayable_versions() == []
    assert ContractCodec.authenticated_versions() == []
    assert {:unsupported, "command_codec_not_registered"} = Replayability.classify(1, command)
  end

  test "bad locator, unregistered spec, and wrong scope fail without writes", context do
    version_count = Repo.aggregate(CanonicalVersion, :count, :id)
    mutation_count = Repo.aggregate(CanonicalMutation, :count, :id)
    group_count = Repo.aggregate(LedgerMutationGroup, :count, :id)
    mutation_context = mutation_context(context.tenant.id)
    {canonical, payload} = canonical_payload(context.connection.id)
    mutation_event = event(mutation_context, 1, "invalid")

    assert {:error, {:invalid_provenance, "test resource locator invalid"}} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               Map.drop(payload, ["source_id"]),
               mutation_context,
               mutation_event
             )

    assert {:error, :provenance_resource_not_registered} =
             ResourceWriter.persist(
               create_spec("test.provenance_resource", Expense),
               context.tenant,
               canonical,
               payload,
               mutation_context,
               mutation_event
             )

    wrong_scope =
      MutationEventContext.new!(mutation_context,
        event_idempotency_scope: "#{mutation_context.idempotency_scope}:expense",
        event_idempotency_key: "wrong-scope",
        group_ordinal: 1
      )

    assert {:error, :mutation_event_scope_mismatch} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               mutation_context,
               wrong_scope
             )

    assert Repo.aggregate(CanonicalVersion, :count, :id) == version_count
    assert Repo.aggregate(CanonicalMutation, :count, :id) == mutation_count
    assert Repo.aggregate(LedgerMutationGroup, :count, :id) == group_count
  end

  test "propagation normalizes a locator before resolving its existing base", context do
    {canonical, payload} = canonical_payload(context.connection.id, "normalized-source")
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    update_context = mutation_context(context.tenant.id)
    raw_payload = Map.put(payload, "source_id", "  NORMALIZED-SOURCE ")

    assert {:ok, update_event} =
             ResourcePropagation.event_context(
               ContractSpec,
               update_context,
               raw_payload,
               "update",
               target_document_id: created.document.id
             )

    assert update_event.expected_base_version_id == created.version.id
  end

  test "server-authored expected base locks and authenticates the live document", context do
    {canonical, payload} = canonical_payload(context.connection.id, "expected-base-fresh")
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    base_hash = ContractCodec.content_hash(created.version)
    update_context = mutation_context(context.tenant.id)
    update_payload = Map.put(payload, "description", "authenticated update")

    assert {:ok, {:ok, update_event}} =
             Repo.transaction(fn ->
               Repo.put_tenant(context.tenant.id)

               ResourcePropagation.event_context(
                 ContractSpec,
                 update_context,
                 update_payload,
                 "update",
                 target_document_id: created.document.id,
                 expected_base_version_id: created.version.id,
                 expected_base_content_hash: base_hash
               )
             end)

    assert update_event.expected_base_version_id == created.version.id
    assert update_event.expected_base_content_hash == base_hash
  end

  test "an exact expected-base retry converges after the head advances", context do
    {canonical, payload} = canonical_payload(context.connection.id, "expected-base-retry")
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    base_hash = ContractCodec.content_hash(created.version)
    update_context = mutation_context(context.tenant.id)
    update_payload = Map.put(payload, "description", "retry-stable update")

    persist = fn submitted_payload ->
      Repo.transaction(fn ->
        Repo.put_tenant(context.tenant.id)

        with {:ok, update_event} <-
               ResourcePropagation.event_context(
                 ContractSpec,
                 update_context,
                 submitted_payload,
                 "update",
                 target_document_id: created.document.id,
                 expected_base_version_id: created.version.id,
                 expected_base_content_hash: base_hash
               ),
             {:ok, result} <-
               ResourceWriter.persist(
                 ContractSpec,
                 context.tenant,
                 canonical,
                 submitted_payload,
                 update_context,
                 update_event,
                 policy_enqueue_fun: successful_enqueue(),
                 finalize_group?: true
               ) do
          result
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end

    assert {:ok, first} = persist.(update_payload)
    assert first.version.parent_version_id == created.version.id
    assert {:ok, retry} = persist.(update_payload)
    assert retry.mutation.id == first.mutation.id
    assert retry.version.id == first.version.id

    counts = persistence_counts()

    assert {:error, :event_idempotency_conflict} =
             persist.(Map.put(update_payload, "description", "caller drift"))

    assert persistence_counts() == counts
  end

  test "expected-base authority rejects partial, stale, drifted, and cross-tenant claims",
       context do
    {canonical, payload} = canonical_payload(context.connection.id, "expected-base-reject")
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    base_hash = ContractCodec.content_hash(created.version)
    counts = persistence_counts()

    assert_pinned_event_error(
      context.tenant.id,
      mutation_context(context.tenant.id),
      payload,
      created.document.id,
      [expected_base_version_id: created.version.id],
      :resource_expected_base_authority_invalid
    )

    assert_pinned_event_error(
      context.tenant.id,
      mutation_context(context.tenant.id),
      payload,
      created.document.id,
      [expected_base_content_hash: base_hash],
      :resource_expected_base_authority_invalid
    )

    assert_pinned_event_error(
      context.tenant.id,
      mutation_context(context.tenant.id),
      payload,
      created.document.id,
      [
        expected_base_version_id: Ecto.UUID.generate(),
        expected_base_content_hash: base_hash
      ],
      :resource_expected_base_mismatch
    )

    assert_pinned_event_error(
      context.tenant.id,
      mutation_context(context.tenant.id),
      payload,
      created.document.id,
      [
        expected_base_version_id: created.version.id,
        expected_base_content_hash: String.duplicate("f", 64)
      ],
      :resource_expected_base_mismatch
    )

    other_tenant = TenantsFixtures.tenant_fixture()

    assert_pinned_event_error(
      other_tenant.id,
      mutation_context(other_tenant.id),
      payload,
      created.document.id,
      [
        expected_base_version_id: created.version.id,
        expected_base_content_hash: base_hash
      ],
      :resource_update_target_missing
    )

    Repo.with_tenant(context.tenant.id, fn ->
      from(expense in Expense, where: expense.id == ^created.document.id)
      |> Repo.update_all(set: [approval_status: :rejected])
    end)

    assert_pinned_event_error(
      context.tenant.id,
      mutation_context(context.tenant.id),
      payload,
      created.document.id,
      [
        expected_base_version_id: created.version.id,
        expected_base_content_hash: base_hash
      ],
      :resource_expected_document_mismatch
    )

    Repo.put_tenant(context.tenant.id)
    assert persistence_counts() == counts
  end

  test "a nil-version legacy baseline authenticates only its exact stored hash", context do
    {canonical, payload} = canonical_payload(context.connection.id, "expected-base-legacy")
    create_context = mutation_context(context.tenant.id)

    assert {:ok, created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               create_context,
               event(create_context, 1, "create"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    base_hash = ContractCodec.content_hash(created.version)

    assert {:ok, baseline} =
             Versioning.create_version(
               created.document,
               ContractSpec.document_type(),
               context.tenant.id,
               transition_baseline?: true,
               payload_map: created.version.payload,
               canonical_content_hash: base_hash,
               canonical_content_hash_version: ContractCodec.content_hash_version()
             )

    assert {:ok, {:ok, transition_event}} =
             Repo.transaction(fn ->
               Repo.put_tenant(context.tenant.id)

               ResourcePropagation.event_context(
                 ContractSpec,
                 mutation_context(context.tenant.id),
                 Map.put(payload, "description", "first attributed command"),
                 "legacy-transition",
                 target_document_id: created.document.id,
                 expected_base_version_id: nil,
                 expected_base_content_hash: base_hash
               )
             end)

    assert transition_event.expected_base_version_id == baseline.id
    assert transition_event.expected_base_content_hash == base_hash
    assert transition_event.causation_mutation_id == nil
    assert transition_event.root_mutation_id == nil
  end

  test "legacy-enabled propagation distinguishes transition-required from invalid history",
       context do
    transition_document_id = Ecto.UUID.generate()

    insert_propagation_version!(
      context.tenant.id,
      transition_document_id,
      "invoice",
      1
    )

    assert {:error, {:resource_document_type_transition_required, "invoice", "finance.invoice"}} =
             ResourcePropagation.current_version(
               InvoiceTransitionSpec,
               context.tenant.id,
               transition_document_id
             )

    invalid_document_id = Ecto.UUID.generate()
    insert_propagation_version!(context.tenant.id, invalid_document_id, "invoice", 2)

    assert {:error, :resource_head_integrity_invalid} =
             ResourcePropagation.current_version(
               InvoiceTransitionSpec,
               context.tenant.id,
               invalid_document_id
             )
  end

  test "same-event retry fails closed when its canonical document is missing", context do
    {canonical, payload} = canonical_payload(context.connection.id)
    mutation_context = mutation_context(context.tenant.id)
    mutation_event = event(mutation_context, 1, "missing-document")

    assert {:ok, _created} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               mutation_context,
               mutation_event,
               policy_enqueue_fun: successful_enqueue()
             )

    Process.put({ContractAdapter, :hide_documents?}, true)
    on_exit(fn -> Process.delete({ContractAdapter, :hide_documents?}) end)

    assert {:error, :mutation_document_missing} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               mutation_context,
               mutation_event
             )
  end

  test "persisted version mismatches roll back before mutation and policy", context do
    for fault <- [:returned_document_type, :persisted_content_hash] do
      source_id = "version-fault-#{fault}"
      {canonical, payload} = canonical_payload(context.connection.id, source_id)
      mutation_context = mutation_context(context.tenant.id)

      expected_reason =
        case fault do
          :returned_document_type -> :persisted_version_return_mismatch
          :persisted_content_hash -> :persisted_version_content_hash_mismatch
        end

      assert {:error, ^expected_reason} =
               ResourceWriter.persist(
                 ContractSpec,
                 context.tenant,
                 canonical,
                 payload,
                 mutation_context,
                 event(mutation_context, 1, source_id),
                 version_fault: fault,
                 policy_enqueue_fun: fn _version, _tenant_id ->
                   send(self(), {:policy_enqueued, fault})
                   {:error, :unexpected_policy_enqueue}
                 end
               )

      refute_received {:policy_enqueued, ^fault}
      refute Repo.exists?(from(expense in Expense, where: expense.source_id == ^source_id))
    end
  end

  test "writer step accepts only a complete trusted pair and binding is executable", context do
    assert :ok = ResourceContract.validate_spec(ContractSpec)
    assert ContractReactor.__resource_writer_step__() == ContractSpec.reactor_entrypoint()

    {canonical, payload} = canonical_payload(context.connection.id)
    args = %{tenant: context.tenant, canonical: canonical, payload_map: payload}
    mutation_context = mutation_context(context.tenant.id)

    assert {:error, {:persistence_failed, :mutation_context_pair_required}} =
             ResourceWriterStep.dispatch(ContractSpec, args, %{})

    assert {:error, {:persistence_failed, :mutation_context_pair_required}} =
             ResourceWriterStep.dispatch(ContractSpec, args, %{mutation_context: mutation_context})

    assert {:ok, effect} =
             Reactor.run(ContractReactor, args, %{
               mutation_context: mutation_context,
               mutation_event: event(mutation_context, 1, "step"),
               policy_enqueue_fun: successful_enqueue(),
               finalize_mutation_group?: true
             })

    assert effect.document_type == ContractSpec.document_type()
    assert effect.mutation_outcome == :version_created
  end

  test "a late unsupported dependency disposition fails closed as a normal writer error",
       context do
    Process.put(
      {ContractAdapter, :prepare_dependencies_result},
      {:legacy_unsupported, "after_save_hook_legacy_unsupported"}
    )

    on_exit(fn ->
      Process.delete({ContractAdapter, :prepare_dependencies_result})
    end)

    source_id = "late-legacy-disposition-#{System.unique_integer([:positive])}"
    {canonical, payload} = canonical_payload(context.connection.id, source_id)
    mutation_context = mutation_context(context.tenant.id)

    assert {:error, :after_save_hook_legacy_disposition_required} =
             ResourceWriter.persist(
               ContractSpec,
               context.tenant,
               canonical,
               payload,
               mutation_context,
               event(mutation_context, 1, source_id),
               policy_enqueue_fun: successful_enqueue(),
               finalize_group?: true
             )

    refute Repo.exists?(from(expense in Expense, where: expense.source_id == ^source_id))
  end

  test "a matching marker and dead anonymous persist step do not activate" do
    spec = create_spec("test.provenance_resource", Expense, DeadMarkerReactor)

    assert {:error, {:invalid_reactor_writer_binding, ^spec, DeadMarkerReactor, _entrypoint}} =
             ResourceContract.validate_spec(spec)
  end

  test "unreturned, guarded, transformed, or miswired shared-writer steps do not activate" do
    for spec <- [
          UnreturnedWriterSpec,
          GuardedWriterSpec,
          TransformedWriterSpec,
          MiswiredWriterSpec
        ] do
      assert {:error, {:invalid_reactor_writer_binding, ^spec, _reactor, _entrypoint}} =
               ResourceContract.validate_spec(spec)
    end
  end

  test "production row validation requires authenticated aliases and a shared writer binding" do
    row = %{
      id: ContractSpec.resource_id(),
      resource: ContractSpec.resource(),
      reactor: ContractSpec.reactor(),
      document_types: [ContractSpec.document_type()],
      provenance_legacy_document_types: [],
      provenance_spec: ContractSpec,
      provenance_status: :implemented
    }

    assert :ok = GlMutationRegistry.validate_resource_spec_row(row)

    assert {:error, issues} =
             GlMutationRegistry.validate_resource_spec_row(%{
               row
               | provenance_legacy_document_types: ["legacy.test"]
             })

    assert Enum.any?(
             issues,
             &(&1.kind == :resource_spec_legacy_document_type_transition_invalid)
           )

    assert {:error, issues} =
             GlMutationRegistry.validate_resource_spec_row(%{row | reactor: String})

    assert Enum.any?(issues, &(&1.kind == :resource_spec_identity_mismatch))

    assert {:error, [%{kind: :invalid_resource_spec, reason: {:missing_callbacks, String, _, _}}]} =
             GlMutationRegistry.validate_resource_spec_row(%{row | provenance_spec: String})

    duplicate_rows = [row, %{row | id: :duplicate_contract_resource}]
    duplicate_issues = GlMutationRegistry.provenance_identity_issues(duplicate_rows)

    assert Enum.any?(duplicate_issues, &(&1.kind == :duplicate_provenance_event_scope))
    assert Enum.any?(duplicate_issues, &(&1.kind == :duplicate_provenance_codec_id))
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp create_spec(
         document_type,
         resource,
         reactor \\ ContractReactor,
         event_scope \\ "dynamic"
       ) do
    suffix = "Spec#{System.unique_integer([:positive])}"
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat([Backfill.Testing.Provenance, suffix])

    {:module, ^module, _binary, _exports} =
      Module.create(
        module,
        quote do
          def resource_id, do: :dynamic_contract
          def resource, do: unquote(resource)
          def reactor, do: unquote(reactor)

          def reactor_entrypoint,
            do: %{
              step: :persist,
              module: Backfill.Provenance.ResourceWriterStep,
              function: :dispatch,
              arguments: %{
                tenant: {:input, :tenant},
                canonical: {:input, :canonical},
                payload_map: {:input, :payload_map}
              }
            }

          def document_type, do: unquote(document_type)
          def event_scope, do: unquote(event_scope)
          def actor_actions, do: [:create, :update]
          def codec, do: Backfill.Testing.Provenance.ContractCodec
          def adapter, do: Backfill.Testing.Provenance.ContractAdapter
          def writer, do: Backfill.Provenance.ResourceWriter
        end,
        Macro.Env.location(__ENV__)
      )

    module
  end

  defp mutation_context(tenant_id) do
    MutationContext.for_system(tenant_id,
      executor_id: "resource-contract-test",
      executor_version: "v1",
      executor_digest: String.duplicate("c", 64),
      idempotency_scope: "resource-contract-test",
      idempotency_key: Ecto.UUID.generate()
    )
  end

  defp event(context, ordinal, key, base \\ nil) do
    MutationEventContext.new!(context,
      event_idempotency_scope: "#{context.idempotency_scope}:provenance-contract",
      event_idempotency_key: key,
      group_ordinal: ordinal,
      expected_base_version_id: base && base.id,
      expected_base_content_hash: base && base.canonical_content_hash
    )
  end

  defp canonical_payload(connection_id, source_id \\ nil) do
    source_id = source_id || "contract-#{System.unique_integer([:positive])}"

    canonical =
      CanonicalExpense.from_payload(%{
        expense_id: source_id,
        source_id: source_id,
        source_system: "contract-test",
        connection_id: connection_id,
        amount: "100.00",
        currency: "USD",
        expense_date: ~D[2026-07-22],
        status: "approved",
        metadata: %{}
      })

    {canonical, CanonicalExpense.to_map(canonical)}
  end

  defp assert_pinned_event_error(
         tenant_id,
         context,
         payload,
         target_document_id,
         authority,
         expected_reason
       ) do
    assert {:ok, {:error, ^expected_reason}} =
             Repo.transaction(fn ->
               Repo.put_tenant(tenant_id)

               ResourcePropagation.event_context(
                 ContractSpec,
                 context,
                 payload,
                 Ecto.UUID.generate(),
                 [target_document_id: target_document_id] ++ authority
               )
             end)
  end

  defp persistence_counts do
    %{
      groups: Repo.aggregate(LedgerMutationGroup, :count, :id),
      jobs: Repo.aggregate(Oban.Job, :count, :id),
      mutations: Repo.aggregate(CanonicalMutation, :count, :id),
      versions: Repo.aggregate(CanonicalVersion, :count, :id)
    }
  end

  defp insert_propagation_version!(tenant_id, document_id, document_type, sequence) do
    now = DateTime.utc_now()
    payload = %{}

    {1, _rows} =
      Repo.insert_all(CanonicalVersion, [
        %{
          id: Ecto.UUID.generate(),
          tenant_id: tenant_id,
          document_id: document_id,
          document_type: document_type,
          currency: "USD",
          total_amount: Decimal.new("1.00"),
          document_date: ~D[2026-07-23],
          recorded_at: now,
          payload_hash: Hash.compute_hash(payload),
          payload: payload,
          latest: true,
          parent_version_id: nil,
          version_sequence: sequence,
          version_type: :initial,
          document_status: :active,
          changes: %{},
          provenance_coverage_state: :legacy_unattributed,
          provenance_coverage_reason: nil,
          inserted_at: now,
          updated_at: now
        }
      ])

    :ok
  end

  defp successful_enqueue, do: &RunPoliciesWorker.enqueue/2
end
