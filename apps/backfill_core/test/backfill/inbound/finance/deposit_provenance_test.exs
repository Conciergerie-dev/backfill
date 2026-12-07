# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.DepositProvenanceTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.{DepositReactor, DepositWorkflow, PaymentReactor}
  alias Backfill.Policies.Engine

  alias Backfill.Provenance.Adapters.Deposit, as: DepositAdapter
  alias Backfill.Provenance.Codecs.Deposit, as: DepositCodec
  alias Backfill.Provenance.{HookExecutionEvidence, ResourceContract, StoredIntegrity}
  alias Backfill.Provenance.Specs.Deposit, as: DepositSpec
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    PolicyRun,
    QuarantineRecord,
    TenantConnection
  }

  alias Backfill.Resources.Finance.{Account, Deposit, JournalEntry, Payment}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.RunPoliciesWorker
  alias Ecto.Adapters.SQL.Sandbox

  @accepted_at ~U[2026-07-31 08:09:10.123456Z]

  test "the deposit spec declares its reactor and supported actions" do
    assert ResourceContract.validate_spec(DepositSpec) == :ok
    assert DepositSpec.resource_id() == :deposit
    assert DepositSpec.document_type() == "finance.deposit"
    assert DepositSpec.codec() == DepositCodec
    assert DepositSpec.adapter() == DepositAdapter
    assert DepositSpec.reactor() == DepositReactor
    assert DepositReactor.__resource_writer_step__() == DepositSpec.reactor_entrypoint()
    assert DepositSpec.actor_actions() == [:create, :update, :void, :delete]
  end

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)
    tenant = TenantsFixtures.committed_tenant_fixture(%{with_default_chart: true})

    revenue = account!(tenant, "deposit-revenue", "revenue", "sales")
    cash = account!(tenant, "deposit-cash", "asset", "cash")

    Repo.with_tenant(tenant.id, fn ->
      assert {2, _} =
               Account
               |> where([account], account.id in ^[revenue.id, cash.id])
               |> Repo.update_all(set: [code: nil])
    end)

    connection = connection!(tenant, "deposit-provenance")

    actor =
      Actor.for_api_client(tenant,
        api_client_id: "deposit-provenance-test",
        api_client_name: "Deposit Provenance Test",
        scopes: ["finance:read", "finance:write"]
      )

    %{actor: actor, cash: cash, connection: connection, revenue: revenue, tenant: tenant}
  end

  test "create, retry, no-op, and A-B-A retain exact occurrences and stable line identity",
       context do
    assert TenantRecords.get!(context.tenant.id, Account, context.cash.id).code == nil
    assert TenantRecords.get!(context.tenant.id, Account, context.revenue.id).code == nil

    create_payload = payload(context)
    create_key = Ecto.UUID.generate()
    first = process!(context, create_payload, :create, create_key)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)
    deposit = TenantRecords.get!(context.tenant.id, Deposit, first.document_id)
    a = Map.put(version1.payload, "deposit_id", version1.payload["source_id"])

    assert version1.document_type == "finance.deposit"
    assert Decimal.equal?(deposit.total_amount, Decimal.new("100"))
    assert mutation1.operation == :create
    assert mutation1.command["entity_reads"] == mutation1.read_set["entity_reads"]
    assert mutation1.command["hook_execution"] == mutation1.read_set["hook_execution"]
    assert mutation1.command["dependency_digest"] == mutation1.read_set["dependency_digest"]
    assert HookExecutionEvidence.authenticates_stored?(mutation1.command, mutation1.read_set, 1)

    assert Enum.map(mutation1.read_set["entity_reads"]["accounts"], & &1["id"]) ==
             Enum.sort([context.cash.id, context.revenue.id])

    assert Enum.map(version1.payload["lines"], & &1["line_key"]) == [
             "provider-deposit-line-1"
           ]

    retry = process!(context, create_payload, :create, create_key)
    assert retry.mutation_id == first.mutation_id
    assert retry.document_version_id == version1.id

    equal = process!(context, a, :update, Ecto.UUID.generate(), first.document_id)
    assert equal.mutation_outcome == :no_op
    assert equal.document_version_id == version1.id

    b =
      a
      |> Map.put("total_amount", "125.00")
      |> put_in(["lines", Access.at(0), "amount"], "125.00")

    changed = process!(context, b, :update, Ecto.UUID.generate(), first.document_id)

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, changed.document_version_id)

    assert version2.parent_version_id == version1.id

    restored = process!(context, a, :update, Ecto.UUID.generate(), first.document_id)

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, restored.document_version_id)

    assert version3.parent_version_id == version2.id
    assert version3.id != version1.id
    assert version3.canonical_content_hash == version1.canonical_content_hash

    assert {:ok, %{version: ^version3}} =
             StoredIntegrity.current_head(context.tenant.id, first.document_id, [
               "finance.deposit"
             ])

    assert length(all_enqueued(worker: RunPoliciesWorker)) == 3
  end

  test "payment assignments authenticate the exact locked head without companion writes or edges",
       context do
    payment = payment!(context)
    payment_head = latest_version!(context.tenant.id, payment.id)

    linked_payload =
      context
      |> payload()
      |> Map.put("lines", [
        %{
          "source_document_type" => "payment",
          "source_document_id" => payment.id,
          "source_document_number" => payment.source_id,
          "amount" => "100.00",
          "currency" => "USD",
          "customer_id" => nil,
          "description" => "Authenticated payment assignment",
          "dimensions" => %{},
          "metadata" => %{}
        }
      ])

    payment_versions_before = version_count(context.tenant.id, payment.id)
    first = process!(context, linked_payload, :create, Ecto.UUID.generate())

    deposit_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)
    [read] = mutation.read_set["entity_reads"]["source_documents"]
    [line] = deposit_version.payload["lines"]

    assert read["entity"] == "payment"
    assert read["id"] == payment.id
    assert read["assignment_id"] == line["line_key"]
    assert read["version_id"] == payment_head.id
    assert read["version_sequence"] == payment_head.version_sequence
    assert read["content_hash"] == StoredIntegrity.content_hash(payment_head)
    assert mutation.causation_mutation_id == nil
    assert mutation.root_mutation_id == nil
    assert TenantRecords.get!(context.tenant.id, Payment, payment.id).id == payment.id
    assert version_count(context.tenant.id, payment.id) == payment_versions_before

    update_payload =
      deposit_version.payload
      |> Map.put("deposit_id", deposit_version.payload["source_id"])
      |> update_in(["lines", Access.at(0)], &Map.drop(&1, ["line_key", "line_ref"]))

    no_op = process!(context, update_payload, :update, Ecto.UUID.generate(), first.document_id)
    assert no_op.mutation_outcome == :no_op

    forged_payload = put_in(update_payload, ["lines", Access.at(0), "amount"], "99.00")
    before = deposit_counts(context.tenant.id)

    assert_processing_error(
      DepositWorkflow.process(
        context.tenant,
        forged_payload,
        actor: context.actor,
        actor_provenance:
          provenance(:update, Ecto.UUID.generate(), first.document_id, @accepted_at),
        quarantine?: false
      ),
      "deposit_payment_line_mismatch"
    )

    assert deposit_counts(context.tenant.id) == before
    assert version_count(context.tenant.id, payment.id) == payment_versions_before
  end

  test "cross-tenant linked documents and forged account UUIDs roll back atomically", context do
    other_tenant = TenantsFixtures.committed_tenant_fixture()
    other_connection = connection!(other_tenant, "deposit-cross-tenant")

    assert {:ok, other_payment_result} =
             Reactor.run(PaymentReactor, %{
               tenant: other_tenant,
               payload: payment_payload(other_connection.id, "other-tenant-payment")
             })

    before = deposit_counts(context.tenant.id)

    cross_tenant_payload =
      context
      |> payload()
      |> put_in(["lines", Access.at(0)], %{
        "source_document_type" => "payment",
        "source_document_id" => other_payment_result.document_id,
        "amount" => "100.00",
        "currency" => "USD",
        "dimensions" => %{},
        "metadata" => %{}
      })

    assert_processing_error(
      DepositWorkflow.process(
        context.tenant,
        cross_tenant_payload,
        actor: context.actor,
        actor_provenance: provenance(:create, Ecto.UUID.generate(), nil, @accepted_at),
        quarantine?: false
      ),
      "deposit_payment_dependency_missing"
    )

    forged_account_payload =
      Map.put(payload(context), "deposit_to_account_id", Ecto.UUID.generate())

    assert_processing_error(
      DepositWorkflow.process(
        context.tenant,
        forged_account_payload,
        actor: context.actor,
        actor_provenance: provenance(:create, Ecto.UUID.generate(), nil, @accepted_at),
        quarantine?: false
      ),
      "deposit_account_dependency_invalid"
    )

    assert deposit_counts(context.tenant.id) == before
  end

  test "lifecycle authority emits retry-stable void and delete tombstones", context do
    first = process!(context, payload(context), :create, Ecto.UUID.generate())
    deposit = TenantRecords.get!(context.tenant.id, Deposit, first.document_id)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    invalid_update =
      version1.payload
      |> Map.put("deposit_id", version1.payload["source_id"])
      |> Map.put("status", "void")

    assert_processing_error(
      DepositWorkflow.process(
        context.tenant,
        invalid_update,
        actor: context.actor,
        actor_provenance:
          provenance(:update, Ecto.UUID.generate(), first.document_id, @accepted_at),
        quarantine?: false
      ),
      "deposit_lifecycle_action_required"
    )

    void_key = Ecto.UUID.generate()
    voided = action!(context, deposit, :void, void_key)
    void_head = latest_version!(context.tenant.id, first.document_id)

    void_mutation =
      TenantRecords.one!(
        context.tenant.id,
        where(CanonicalMutation, result_version_id: ^void_head.id)
      )

    assert voided.status == :void
    assert void_head.version_type == :tombstone
    assert void_mutation.operation == :void
    assert void_mutation.command["semantic_action"] == "void"

    retry = action!(context, deposit, :void, void_key)
    assert retry.id == voided.id
    assert latest_version!(context.tenant.id, first.document_id).id == void_head.id

    second = process!(context, payload(context), :create, Ecto.UUID.generate())
    second_deposit = TenantRecords.get!(context.tenant.id, Deposit, second.document_id)
    deleted = action!(context, second_deposit, :delete, Ecto.UUID.generate())
    delete_head = latest_version!(context.tenant.id, second.document_id)

    delete_mutation =
      TenantRecords.one!(
        context.tenant.id,
        where(CanonicalMutation, result_version_id: ^delete_head.id)
      )

    assert deleted.status == :void
    assert delete_head.version_type == :tombstone
    assert delete_mutation.operation == :tombstone
    assert delete_mutation.command["semantic_action"] == "delete"

    assert {:error, :deposit_physical_destroy_forbidden} =
             DepositAdapter.semantic_action(
               context.tenant,
               second_deposit,
               :destroy,
               nil,
               %{},
               []
             )
  end

  test "authenticated update bridges one exact legacy Deposit base and rejects raw tampering",
       context do
    legacy_payload = payload(context)

    assert {:ok, legacy_result} =
             DepositWorkflow.process(context.tenant, legacy_payload, quarantine?: false)

    legacy =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy_result.document_version_id)

    assert legacy.mutation_id == nil
    assert legacy.provenance_coverage_state == :unsupported
    assert legacy.provenance_coverage_reason == "mutation_context_not_propagated"
    refute StoredIntegrity.content_hash(legacy) == DepositCodec.content_hash(legacy)

    update_payload =
      legacy.payload
      |> Map.put("deposit_id", legacy.payload["source_id"])
      |> Map.put("memo", "Authenticated legacy transition")

    bridged =
      process!(
        context,
        update_payload,
        :update,
        Ecto.UUID.generate(),
        legacy_result.document_id
      )

    bridged_version_id = bridged.document_version_id

    assert {:ok, %{id: ^bridged_version_id}} =
             StoredIntegrity.current_head(context.tenant.id, legacy_result.document_id, [
               "finance.deposit"
             ])

    tampered_payload = payload(context)

    assert {:ok, tampered_result} =
             DepositWorkflow.process(context.tenant, tampered_payload, quarantine?: false)

    tampered_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, tampered_result.document_version_id)

    now = DateTime.utc_now()

    tampered_attrs =
      tampered_version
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
        payload: Map.put(tampered_version.payload, "memo", "tampered"),
        payload_hash: String.duplicate("0", 64),
        canonical_content_hash: nil,
        canonical_content_hash_version: nil,
        mutation_id: nil,
        provenance_coverage_state: :legacy_unattributed,
        provenance_coverage_reason: nil,
        latest: false,
        parent_version_id: tampered_version.id,
        version_sequence: tampered_version.version_sequence + 1,
        version_type: :correction,
        inserted_at: now,
        updated_at: now
      })

    assert {1, _rows} =
             TenantRecords.insert_all(context.tenant.id, CanonicalVersion, [tampered_attrs])

    assert {:error, :stored_history_integrity_invalid} =
             StoredIntegrity.current_head(context.tenant.id, tampered_result.document_id, [
               "finance.deposit"
             ])
  end

  test "policy execution is exactly once and a semantic tombstone reverses its journal",
       context do
    first = process!(context, payload(context), :create, Ecto.UUID.generate())
    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    deposit = TenantRecords.get!(context.tenant.id, Deposit, first.document_id)

    assert {:ok, [first_run]} = Engine.run_for_canonical(version)
    assert {:ok, run} = first_run
    assert is_binary(run.journal_entry_id)
    assert {:ok, [ok: :already_processed]} = Engine.run_for_canonical(version)

    assert TenantRecords.count(
             context.tenant.id,
             from(policy_run in PolicyRun,
               where: policy_run.canonical_document_version_id == ^version.id
             )
           ) == 1

    action!(context, deposit, :delete, Ecto.UUID.generate())
    tombstone = latest_version!(context.tenant.id, first.document_id)
    assert {:ok, {:tombstone_reversed, 1}} = Engine.run_for_canonical(tombstone)

    assert TenantRecords.get!(context.tenant.id, JournalEntry, run.journal_entry_id).status ==
             :reversed

    assert %JournalEntry{status: :posted} =
             TenantRecords.one!(
               context.tenant.id,
               where(JournalEntry, [entry], entry.reverses_entry_id == ^run.journal_entry_id)
             )
  end

  test "policy enqueue failure rolls back root, version, lines, mutation, and quarantine",
       context do
    before = deposit_counts(context.tenant.id)

    assert_processing_error(
      DepositWorkflow.process(
        context.tenant,
        payload(context),
        actor: context.actor,
        actor_provenance: provenance(:create, Ecto.UUID.generate(), nil, @accepted_at),
        policy_enqueue_fun: fn _version, _tenant_id -> {:error, :forced_policy_failure} end
      ),
      "forced_policy_failure"
    )

    assert deposit_counts(context.tenant.id) == before
  end

  defp process!(context, deposit_payload, action, key, target_document_id \\ nil) do
    assert {:ok, result} =
             DepositWorkflow.process(
               context.tenant,
               deposit_payload,
               actor: context.actor,
               actor_provenance: provenance(action, key, target_document_id, @accepted_at),
               quarantine?: false
             )

    result
  end

  defp action!(context, deposit, action, key) do
    assert {:ok, updated} =
             DepositWorkflow.perform_action(
               context.tenant,
               deposit,
               action,
               actor: context.actor,
               actor_provenance: provenance(action, key, deposit.id, @accepted_at),
               quarantine?: false
             )

    updated
  end

  defp provenance(action, key, target_document_id, accepted_at) do
    [
      surface: :api,
      action: action,
      idempotency_key: key,
      correlation_id: key,
      accepted_at: accepted_at,
      executor_id: "DepositProvenanceTest:#{action}"
    ]
    |> then(fn provenance ->
      if target_document_id,
        do: Keyword.put(provenance, :target_document_id, target_document_id),
        else: provenance
    end)
  end

  defp payload(context) do
    source_id = "deposit-#{System.unique_integer([:positive])}"

    %{
      "deposit_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "document_number" => "DEP-PROVENANCE",
      "status" => "pending",
      "currency" => "USD",
      "total_amount" => "100.00",
      "deposit_date" => "2026-07-31",
      "deposit_to_account_id" => context.cash.id,
      "dimensions" => %{},
      "metadata" => %{"business_reference" => "deposit-1"},
      "lines" => [
        %{
          "line_key" => "provider-deposit-line-1",
          "line_ref" => "provider-deposit-line-1",
          "source_document_type" => "other",
          "amount" => "100.00",
          "currency" => "USD",
          "account_id" => context.revenue.id,
          "account_code" => nil,
          "description" => "Other funds",
          "dimensions" => %{},
          "metadata" => %{}
        }
      ]
    }
  end

  defp payment!(context) do
    assert {:ok, result} =
             Reactor.run(PaymentReactor, %{
               tenant: context.tenant,
               payload: payment_payload(context.connection.id, "deposit-payment")
             })

    TenantRecords.get!(context.tenant.id, Payment, result.document_id)
  end

  defp payment_payload(connection_id, prefix) do
    source_id = "#{prefix}-#{System.unique_integer([:positive])}"

    %{
      "payment_id" => source_id,
      "source_id" => source_id,
      "source_system" => "test",
      "connection_id" => connection_id,
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "pending",
      "occurred_at" => "2026-07-31T08:00:00Z",
      "payment_method" => "card",
      "metadata" => %{}
    }
  end

  defp account!(tenant, prefix, type, sub_type) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "#{prefix}-#{System.unique_integer([:positive])}",
        name: "Deposit dependency without code",
        type: type,
        sub_type: sub_type,
        active: true
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp connection!(tenant, prefix) do
    Ash.create!(
      TenantConnection,
      %{
        connector: "test",
        connection_id: "#{prefix}-#{System.unique_integer([:positive])}",
        label: "Deposit Provenance",
        enabled: true,
        config: %{}
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp latest_version!(tenant_id, document_id) do
    TenantRecords.one!(
      tenant_id,
      where(CanonicalVersion, document_id: ^document_id, latest: true)
    )
  end

  defp version_count(tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(CanonicalVersion, document_id: ^document_id))
  end

  defp deposit_counts(tenant_id) do
    Map.new(
      [Deposit, DocumentLine, CanonicalMutation, QuarantineRecord, CanonicalVersion],
      fn resource ->
        {resource, TenantRecords.count(tenant_id, resource)}
      end
    )
  end

  defp assert_processing_error({:error, reason}, expected) do
    assert inspect(reason) =~ expected
  end

  defp assert_processing_error(result, expected) do
    flunk("expected #{expected} processing error, got: #{inspect(result)}")
  end
end
