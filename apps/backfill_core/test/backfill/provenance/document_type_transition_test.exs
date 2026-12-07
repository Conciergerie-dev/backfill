# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.DocumentTypeTransitionTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Documents.Hash
  alias Backfill.Domains.Platform
  alias Backfill.Inbound.Finance.VendorBillReactor

  alias Backfill.Provenance.{
    DocumentTypeTransition,
    DocumentTypeTransitionCodec,
    MutationContext,
    Replayability
  }

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.VendorBill
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Platform.create_connection!(
        %{
          connector: "test",
          connection_id: "type-transition-#{System.unique_integer([:positive])}",
          label: "Document Type Transition",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "appends an authenticated successor without rewriting legacy evidence", context do
    {legacy, document} = legacy_vendor_bill(context)
    original = immutable_version_evidence(legacy)
    original_lines = lines_for(legacy)
    assert [_line | _rest] = original_lines
    policy_job_count = length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker))
    mutation_context = transition_context(context.tenant.id, "append")

    assert {:ok, event} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "event-1"
             )

    assert {:ok, transition} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               mutation_context,
               event
             )

    persisted_legacy = TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
    assert immutable_version_evidence(persisted_legacy) == original
    refute persisted_legacy.latest

    assert transition.outcome == :version_created
    assert transition.version.document_type == "finance.vendor_bill"
    assert transition.version.parent_version_id == legacy.id
    assert transition.version.payload == legacy.payload
    assert transition.version.payload_hash == legacy.payload_hash
    assert transition.version.mutation_id == transition.mutation.id
    assert transition.mutation.operation == :document_type_transition
    assert transition.mutation.expected_base_version_id == legacy.id
    assert transition.mutation.result_version_id == transition.version.id
    assert transition.mutation.replayability == :unsupported

    assert transition.mutation.replayability_reason ==
             "document_type_transition_requires_structural_interpretation"

    assert transition.mutation.command["from_document_type"] == "vendor_bill"
    assert transition.mutation.command["to_document_type"] == "finance.vendor_bill"
    refute Map.has_key?(transition.mutation.command, "payload")

    assert DocumentTypeTransition.authenticates_version_types?(
             transition.mutation,
             persisted_legacy,
             transition.version
           )

    refute DocumentTypeTransition.authenticates_version_types?(
             %{
               transition.mutation
               | command:
                   Map.put(transition.mutation.command, "document_id", Ecto.UUID.generate())
             },
             persisted_legacy,
             transition.version
           )

    assert {:unsupported, "document_type_transition_requires_structural_interpretation"} =
             Replayability.classify(
               DocumentTypeTransitionCodec.version(),
               transition.mutation.command
             )

    assert DocumentTypeTransitionCodec.retained_versions() == [1]

    assert Enum.map(lines_for(transition.version), &line_evidence/1) ==
             Enum.map(original_lines, &line_evidence/1)

    assert length(all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)) ==
             policy_job_count
  end

  test "same-event retry, canonical no-op, and legacy recurrence remain distinct", context do
    {legacy, document} = legacy_vendor_bill(context)
    mutation_context = transition_context(context.tenant.id, "retry")

    assert {:ok, event} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "event-1"
             )

    assert {:ok, first} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               mutation_context,
               event
             )

    assert {:ok, retry_event} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "event-1"
             )

    assert {:ok, retry} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               mutation_context,
               retry_event
             )

    assert retry.mutation.id == first.mutation.id
    assert retry.version.id == first.version.id

    recurrence_context = transition_context(context.tenant.id, "recurrence")

    assert {:ok, recurrence_event} =
             DocumentTypeTransition.event_context(
               recurrence_context,
               document.id,
               "vendor_bill",
               "event-2"
             )

    assert {:ok, recurrence} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               recurrence_context,
               recurrence_event
             )

    assert recurrence.outcome == :no_op
    assert recurrence.version.id == first.version.id
    assert recurrence.mutation.expected_base_version_id == first.version.id
    refute recurrence.mutation.id == first.mutation.id

    recurring_payload =
      valid_payload(context.connection.id)
      |> Map.put("bill_id", document.source_id)
      |> Map.put("total_amount", "175.00")

    assert {:ok, recurring_legacy_result} =
             Reactor.run(VendorBillReactor, %{
               tenant: context.tenant,
               payload: recurring_payload
             })

    recurring_legacy =
      TenantRecords.get!(
        context.tenant.id,
        CanonicalVersion,
        recurring_legacy_result.document_version_id
      )

    assert recurring_legacy.document_type == "vendor_bill"
    assert recurring_legacy.parent_version_id == first.version.id

    second_transition_context =
      transition_context(context.tenant.id, "recurrence-after-legacy")

    assert {:ok, second_transition_event} =
             DocumentTypeTransition.event_context(
               second_transition_context,
               document.id,
               "vendor_bill",
               "event-3"
             )

    assert {:ok, second_transition} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               second_transition_context,
               second_transition_event
             )

    assert second_transition.outcome == :version_created
    assert second_transition.version.parent_version_id == recurring_legacy.id
    assert second_transition.version.document_type == "finance.vendor_bill"

    assert count_for_document(CanonicalVersion, document) == 4
    assert count_for_document(CanonicalMutation, document) == 3

    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id).payload_hash ==
             legacy.payload_hash
  end

  test "a stale base is retained as a rejected occurrence without a canonical effect", context do
    {legacy, document} = legacy_vendor_bill(context)
    mutation_context = transition_context(context.tenant.id, "stale")

    assert {:ok, event} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "stale-event"
             )

    updated_payload =
      valid_payload(context.connection.id)
      |> Map.put("bill_id", document.source_id)
      |> Map.put("total_amount", "125.00")

    assert {:ok, _updated} =
             Reactor.run(VendorBillReactor, %{tenant: context.tenant, payload: updated_payload})

    version_count = count_for_document(CanonicalVersion, document)

    assert {:error, {:stale_expected_base, evidence}} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               mutation_context,
               event
             )

    assert evidence.expected_version_id == legacy.id
    assert count_for_document(CanonicalVersion, document) == version_count

    rejected = TenantRecords.get!(context.tenant.id, CanonicalMutation, evidence.mutation_id)
    assert rejected.outcome == :rejected
    assert rejected.reason_code == "stale_expected_base"
    assert is_nil(rejected.result_version_id)
  end

  test "a persistence failure rolls back group, mutation, version, and head movement", context do
    {legacy, document} = legacy_vendor_bill(context)
    mutation_context = transition_context(context.tenant.id, "rollback")

    assert {:ok, event} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "rollback-event"
             )

    group_count = TenantRecords.count(context.tenant.id, LedgerMutationGroup)

    assert {:error, :forced_line_clone_failure} =
             DocumentTypeTransition.transition(
               context.tenant,
               document.id,
               "vendor_bill",
               mutation_context,
               event,
               clone_lines_fun: fn _base, _version -> {:error, :forced_line_clone_failure} end
             )

    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == group_count
    assert count_for_document(CanonicalMutation, document) == 0
    assert count_for_document(CanonicalVersion, document) == 1
    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id).latest
  end

  test "unknown aliases and cross-tenant targets fail before any occurrence", context do
    {_legacy, document} = legacy_vendor_bill(context)
    mutation_context = transition_context(context.tenant.id, "unknown")

    assert {:error, :document_type_alias_unknown} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "bill",
               "unknown"
             )

    other_tenant = TenantsFixtures.tenant_fixture()
    other_context = transition_context(other_tenant.id, "cross-tenant")

    assert {:error, :document_type_transition_target_missing} =
             DocumentTypeTransition.event_context(
               other_context,
               document.id,
               "vendor_bill",
               "cross-tenant"
             )

    assert count_for_document(CanonicalMutation, document) == 0
  end

  test "a tampered stored lineage fails closed before claiming an occurrence", context do
    {legacy, document} = legacy_vendor_bill(context)
    tampered_payload = Map.put(legacy.payload, "total_amount", "999.00")
    now = DateTime.utc_now()

    tampered_attrs =
      legacy
      |> Map.from_struct()
      |> Map.take([
        :tenant_id,
        :document_id,
        :document_type,
        :subtype,
        :currency,
        :total_amount,
        :document_date,
        :effective_date,
        :recorded_at,
        :status,
        :document_status
      ])
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        payload: tampered_payload,
        payload_hash: Hash.compute_hash(tampered_payload),
        canonical_content_hash: nil,
        canonical_content_hash_version: nil,
        mutation_id: nil,
        provenance_coverage_state: :legacy_unattributed,
        provenance_coverage_reason: nil,
        latest: false,
        parent_version_id: legacy.id,
        version_sequence: legacy.version_sequence + 2,
        version_type: :correction,
        inserted_at: now,
        updated_at: now
      })

    assert {1, _rows} =
             TenantRecords.insert_all(context.tenant.id, CanonicalVersion, [tampered_attrs])

    mutation_context = transition_context(context.tenant.id, "tampered-lineage")

    assert {:error, :stored_history_integrity_invalid} =
             DocumentTypeTransition.event_context(
               mutation_context,
               document.id,
               "vendor_bill",
               "tampered-lineage"
             )

    assert count_for_document(CanonicalMutation, document) == 0
  end

  defp legacy_vendor_bill(context) do
    assert {:ok, result} =
             Reactor.run(VendorBillReactor, %{
               tenant: context.tenant,
               payload: valid_payload(context.connection.id)
             })

    {TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id),
     TenantRecords.get!(context.tenant.id, VendorBill, result.document_id)}
  end

  defp transition_context(tenant_id, key) do
    MutationContext.for_system(tenant_id,
      executor_id: "document-type-transition-test",
      executor_version: "v1",
      executor_digest: String.duplicate("d", 64),
      idempotency_scope: "document-type-transition",
      idempotency_key: key
    )
  end

  defp valid_payload(connection_id) do
    %{
      "bill_id" => "bill-#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "vendor_id" => "vendor-#{System.unique_integer([:positive])}",
      "currency" => "USD",
      "total_amount" => "100.00",
      "bill_date" => "2026-07-23",
      "lines" => [
        %{
          "line_key" => "line-1",
          "line_number" => 1,
          "line_type" => "expense",
          "description" => "Authenticated transition",
          "amount" => "100.00",
          "quantity" => "1"
        }
      ]
    }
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

  defp lines_for(version) do
    DocumentLine
    |> where(
      [line],
      line.document_id == ^version.document_id and line.version_id == ^version.id
    )
    |> order_by([line], asc: line.line_number)
    |> then(&TenantRecords.all(version.tenant_id, &1))
  end

  defp line_evidence(line) do
    Map.take(line, [
      :line_key,
      :line_number,
      :line_type,
      :description,
      :amount,
      :quantity,
      :dimensions
    ])
  end

  defp count_for_document(resource, document) do
    TenantRecords.count(document.tenant_id, where(resource, document_id: ^document.id))
  end
end
