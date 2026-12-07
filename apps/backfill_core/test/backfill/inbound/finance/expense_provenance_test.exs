# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseProvenanceTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Inbound.Finance.ExpenseWorkflow

  alias Backfill.Provenance.{
    CanonicalContent,
    ExpenseWriter,
    MutationContext,
    MutationEventContext
  }

  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.Expense
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Test Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    context =
      MutationContext.for_system(tenant.id,
        executor_id: "expense-provenance-test",
        executor_version: "v1",
        executor_digest: String.duplicate("a", 64),
        idempotency_scope: "expense-provenance-test",
        idempotency_key: Ecto.UUID.generate()
      )

    %{tenant: tenant, connection: connection, context: context}
  end

  test "finalizing a group that was never claimed fails without fabricating a row", context do
    assert {:error, :mutation_group_not_found} =
             ExpenseWriter.finalize_group(context.context, :committed)

    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
  end

  test "explicit nil provenance keys fail before document state changes", context do
    assert {:error, :mutation_context_pair_required} =
             ExpenseWorkflow.process(
               context.tenant,
               payload(context.connection.id, "100.00"),
               mutation_context: nil,
               mutation_event: nil,
               quarantine?: false
             )

    assert TenantRecords.count(context.tenant.id, Expense) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
  end

  test "one open group retains A to B to A and same-event retry identity", context do
    a = payload(context.connection.id, "100.00")

    event1 = event(context.context, 1, "event-1")
    first = process!(context.tenant, a, context.context, event1)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)

    assert mutation1.component_digest_codec_version == 1
    assert mutation1.intent_digest_codec_version == 2
    assert mutation1.mutation_digest_codec_version == 2

    b = Map.put(a, "amount", "125.00")
    event2 = event(context.context, 2, "event-2", version1)
    second = process!(context.tenant, b, context.context, event2)
    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)

    event3 = event(context.context, 3, "event-3", version2)
    third = process!(context.tenant, a, context.context, event3)
    version3 = TenantRecords.get!(context.tenant.id, CanonicalVersion, third.document_version_id)

    assert first.document_id == second.document_id
    assert second.document_id == third.document_id
    assert version2.parent_version_id == version1.id
    assert version3.parent_version_id == version2.id
    assert version3.id != version1.id
    assert version3.payload_hash == version1.payload_hash
    assert version3.canonical_content_hash == version1.canonical_content_hash

    assert [version1.version_sequence, version2.version_sequence, version3.version_sequence] == [
             1,
             2,
             3
           ]

    assert Enum.map(
             [version1.id, version2.id, version3.id],
             &TenantRecords.get!(context.tenant.id, CanonicalVersion, &1).latest
           ) ==
             [false, false, true]

    assert Enum.map(
             all_enqueued(worker: Backfill.Workers.RunPoliciesWorker),
             & &1.args["version_id"]
           )
           |> MapSet.new() ==
             MapSet.new([version1.id, version2.id, version3.id])

    assert {:ok, %LedgerMutationGroup{status: :committed}} =
             ExpenseWriter.finalize_group(context.context, :committed)

    retry = process!(context.tenant, a, context.context, event1)
    assert retry.mutation_id == first.mutation_id
    assert retry.document_version_id == version1.id
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 3
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 3
    assert length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)) == 3

    assert {:error, {:processing_failed, finalized_detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(a, "amount", "150.00"),
               mutation_context: context.context,
               mutation_event: event(context.context, 4, "event-4", version3),
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(finalized_detail) =~ "mutation_group_finalized"

    assert {:ok, %LedgerMutationGroup{status: :committed}} =
             ExpenseWriter.finalize_group(context.context, :committed)
  end

  test "distinct same-content event is an explicit no-op with no document or job rewrite",
       context do
    payload = payload(context.connection.id, "100.00")

    first =
      process!(context.tenant, payload, context.context, event(context.context, 1, "event-1"))

    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    document = TenantRecords.get!(context.tenant.id, Expense, first.document_id)

    second =
      process!(
        context.tenant,
        payload,
        context.context,
        event(context.context, 2, "event-2", version)
      )

    assert second.mutation_outcome == :no_op
    assert second.document_version_id == version.id
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 2
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1
    assert length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)) == 1

    assert TenantRecords.get!(context.tenant.id, Expense, document.id).updated_at ==
             document.updated_at

    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, second.mutation_id)
    assert mutation.expected_base_version_id == version.id
    assert mutation.result_version_id == nil
    assert mutation.outcome == :no_op
  end

  test "changed intent under the same event key conflicts without side effects", context do
    payload = payload(context.connection.id, "100.00")
    event = event(context.context, 1, "event-1")
    first = process!(context.tenant, payload, context.context, event)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(payload, "amount", "999.00"),
               mutation_context: context.context,
               mutation_event: event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "event_idempotency_conflict"
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 1
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1

    assert Decimal.eq?(
             TenantRecords.get!(context.tenant.id, Expense, first.document_id).amount,
             Decimal.new("100.00")
           )
  end

  test "a non-contiguous group ordinal is rejected before another event is written", context do
    payload = payload(context.connection.id, "100.00")

    first =
      process!(context.tenant, payload, context.context, event(context.context, 1, "event-1"))

    base = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(payload, "amount", "125.00"),
               mutation_context: context.context,
               mutation_event: event(context.context, 3, "event-3", base),
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "group_ordinal_conflict"
    assert inspect(detail) =~ "2"
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 1
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1
  end

  test "an existing target requires an authenticated expected base", context do
    payload = payload(context.connection.id, "100.00")

    assert {:ok, legacy} = ExpenseWorkflow.process(context.tenant, payload, quarantine?: false)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(payload, "amount", "125.00"),
               mutation_context: context.context,
               mutation_event: event(context.context, 1, "event-1"),
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "expected_base_required"

    assert Decimal.eq?(
             TenantRecords.get!(context.tenant.id, Expense, legacy.document_id).amount,
             Decimal.new("100.00")
           )

    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
  end

  test "an expected base cannot authorize creation of a missing target", context do
    payload = payload(context.connection.id, "100.00")

    missing_target_event =
      MutationEventContext.new!(context.context,
        group_ordinal: 1,
        event_idempotency_key: "event-1",
        expected_base_version_id: Ecto.UUID.generate(),
        expected_base_content_hash: String.duplicate("a", 64)
      )

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               payload,
               mutation_context: context.context,
               mutation_event: missing_target_event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "expected_base_target_missing"
    assert TenantRecords.count(context.tenant.id, Expense) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
  end

  @tag maintenance_sandbox: :app
  test "an out-of-band create that already gained a version fails closed", context do
    # Simulate a legacy writer that skips the advisory lock and creates a version
    # after the expense writer looks up the target but before it claims the head.
    with_maintenance_role(fn ->
      Repo.query!("""
      CREATE FUNCTION test_inject_expense_version() RETURNS trigger AS $$
      BEGIN
        INSERT INTO canonical_versions (
          tenant_id,
          document_id,
          document_type,
          currency,
          total_amount,
          document_date,
          effective_date,
          recorded_at,
          payload_hash,
          payload,
          latest,
          version_sequence,
          inserted_at,
          updated_at
        ) VALUES (
          NEW.tenant_id,
          NEW.id,
          'finance.expense',
          NEW.currency,
          COALESCE(NEW.total_amount, NEW.amount),
          COALESCE(NEW.document_date, NEW.expense_date),
          NEW.effective_date,
          now(),
          'out-of-band-' || NEW.id::text,
          jsonb_build_object('source_id', NEW.source_id),
          true,
          1,
          now(),
          now()
        );

        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql;
      """)

      Repo.query!("""
      CREATE TRIGGER test_inject_expense_version
      AFTER INSERT ON finance_expenses
      FOR EACH ROW EXECUTE FUNCTION test_inject_expense_version()
      """)
    end)

    # Run the reactor on the connection that can see the uncommitted trigger.
    # The trigger itself injects the competing write at the exact point under test.
    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               payload(context.connection.id, "100.00"),
               reactor_async?: false,
               mutation_context: context.context,
               mutation_event: event(context.context, 1, "event-1"),
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "create_target_already_versioned"
    assert TenantRecords.count(context.tenant.id, Expense) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
  end

  test "same group key with a changed trusted request digest conflicts", context do
    payload = payload(context.connection.id, "100.00")

    first =
      process!(context.tenant, payload, context.context, event(context.context, 1, "event-1"))

    changed_context =
      MutationContext.for_system(context.tenant.id,
        executor_id: "expense-provenance-test",
        executor_version: "v1",
        executor_digest: String.duplicate("b", 64),
        idempotency_scope: context.context.idempotency_scope,
        idempotency_key: context.context.idempotency_key
      )

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               payload,
               mutation_context: changed_context,
               mutation_event: event(changed_context, 1, "event-1"),
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "group_idempotency_conflict"
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 1
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 1
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1

    assert TenantRecords.get!(context.tenant.id, Expense, first.document_id).id ==
             first.document_id
  end

  test "forged expected-base hash is rejected before immutable provenance is written", context do
    payload = payload(context.connection.id, "100.00")

    first =
      process!(context.tenant, payload, context.context, event(context.context, 1, "event-1"))

    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    forged =
      MutationEventContext.new!(context.context,
        group_ordinal: 2,
        event_idempotency_key: "event-2",
        expected_base_version_id: version.id,
        expected_base_content_hash: String.duplicate("f", 64)
      )

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(payload, "amount", "125.00"),
               mutation_context: context.context,
               mutation_event: forged,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "expected_base_content_hash_mismatch"
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 1
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1
    assert length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)) == 1
  end

  test "a stale authenticated base records one bounded rejection and no effective state",
       context do
    a = payload(context.connection.id, "100.00")
    first = process!(context.tenant, a, context.context, event(context.context, 1, "event-1"))
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    b = Map.put(a, "amount", "125.00")

    second =
      process!(context.tenant, b, context.context, event(context.context, 2, "event-2", version1))

    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)
    stale_event = event(context.context, 3, "event-3", version1)

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(a, "amount", "150.00"),
               mutation_context: context.context,
               mutation_event: stale_event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(detail) =~ "stale_expected_base"
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 3
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 2
    assert length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)) == 2
    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, version2.id).latest

    rejected =
      CanonicalMutation
      |> where([mutation], mutation.group_ordinal == 3)
      |> then(&TenantRecords.one!(context.tenant.id, &1))

    assert rejected.outcome == :rejected
    assert rejected.expected_base_version_id == version1.id
    assert rejected.result_version_id == nil

    assert {:error, {:processing_failed, retry_detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               Map.put(a, "amount", "150.00"),
               mutation_context: context.context,
               mutation_event: stale_event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    assert inspect(retry_detail) =~ "stale_expected_base"
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 3
  end

  test "policy enqueue failure rolls back document, version, mutation, lines, and group",
       context do
    payload = payload(context.connection.id, "100.00")

    assert {:error, {:processing_failed, detail}} =
             ExpenseWorkflow.process(
               context.tenant,
               payload,
               mutation_context: context.context,
               mutation_event: event(context.context, 1, "event-1"),
               finalize_mutation_group?: false,
               policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end,
               quarantine?: false
             )

    assert inspect(detail) =~ "injected_failure"
    assert TenantRecords.count(context.tenant.id, Expense) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
    assert all_enqueued(worker: Backfill.Workers.RunPoliciesWorker) == []
  end

  test "the expense writer authenticates and extends a legacy version", context do
    a = payload(context.connection.id, "100.00")

    assert {:ok, legacy} = ExpenseWorkflow.process(context.tenant, a, quarantine?: false)

    legacy_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.document_version_id)

    assert legacy_version.mutation_id == nil
    assert legacy_version.canonical_content_hash == nil

    event =
      MutationEventContext.new!(context.context,
        group_ordinal: 1,
        event_idempotency_key: "event-1",
        expected_base_version_id: legacy_version.id,
        expected_base_content_hash:
          CanonicalContent.hash(legacy_version.document_type, legacy_version.payload)
      )

    updated =
      process!(
        context.tenant,
        Map.put(a, "amount", "125.00"),
        context.context,
        event
      )

    updated_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, updated.document_version_id)

    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, updated.mutation_id)

    assert updated_version.parent_version_id == legacy_version.id
    assert updated_version.mutation_id == mutation.id
    assert mutation.expected_base_version_id == legacy_version.id
    assert mutation.expected_base_content_hash == event.expected_base_content_hash
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 2
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 1
  end

  test "lifecycle helpers reject provenance before mutating a document", context do
    original_payload = payload(context.connection.id, "100.00")
    assert {:ok, created} = ExpenseWorkflow.process(context.tenant, original_payload)
    expense = TenantRecords.get!(context.tenant.id, Expense, created.document_id)
    event = event(context.context, 1, "lifecycle-event")

    assert {:error, :provenance_lifecycle_writer_not_registered} =
             ExpenseWorkflow.update(expense, %{description: "must not persist"},
               tenant: context.tenant.id,
               mutation_context: context.context,
               mutation_event: event
             )

    assert TenantRecords.get!(context.tenant.id, Expense, expense.id).description ==
             expense.description

    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
  end

  defp process!(tenant, payload, context, event) do
    assert {:ok, result} =
             ExpenseWorkflow.process(tenant, payload,
               mutation_context: context,
               mutation_event: event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    result
  end

  defp event(context, ordinal, key, base \\ nil) do
    opts = [group_ordinal: ordinal, event_idempotency_key: key]

    opts =
      if base do
        Keyword.merge(opts,
          expected_base_version_id: base.id,
          expected_base_content_hash:
            base.canonical_content_hash || CanonicalContent.hash(base.document_type, base.payload)
        )
      else
        opts
      end

    MutationEventContext.new!(context, opts)
  end

  defp payload(connection_id, amount) do
    %{
      "expense_id" => "expense-#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "amount" => amount,
      "currency" => "USD",
      "expense_date" => "2026-07-01",
      "vendor_name" => "LedgerCI Test Vendor",
      "description" => "Provenance expense",
      "status" => "approved"
    }
  end
end
