# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.SchemaTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Platform

  @tables ~w(
    ledger_mutation_groups
    canonical_mutations
  )
  @retired_tables ~w(
    ledger_certifications
    ledger_evidence
    ledger_environment_transitions
    ledger_environments
    ledgerci_environment_bindings
    mutation_coverage_activation_boundaries
    mutation_coverage_boundary_heads
    mutation_coverage_epochs
  )
  @digest String.duplicate("a", 64)

  test "every provenance table enables and forces tenant RLS" do
    rls =
      Repo.query!(
        """
        SELECT relname, relrowsecurity, relforcerowsecurity
        FROM pg_class
        WHERE relname = ANY($1)
        """,
        [@tables]
      ).rows
      |> Map.new(fn [table, enabled?, forced?] -> {table, {enabled?, forced?}} end)

    policies =
      Repo.query!(
        """
        SELECT tablename
        FROM pg_policies
        WHERE tablename = ANY($1) AND policyname = 'tenant_isolation'
        """,
        [@tables]
      ).rows
      |> MapSet.new(fn [table] -> table end)

    for table <- @tables do
      assert Map.fetch!(rls, table) == {true, true}
      assert MapSet.member?(policies, table)
    end
  end

  test "group origin snapshots do not retain operational records" do
    referenced_tables =
      Repo.query!("""
      SELECT parent.relname
      FROM pg_constraint AS constraint_record
      INNER JOIN pg_class AS child ON child.oid = constraint_record.conrelid
      INNER JOIN pg_class AS parent ON parent.oid = constraint_record.confrelid
      WHERE constraint_record.contype = 'f'
        AND child.relname = 'ledger_mutation_groups'
      ORDER BY parent.relname
      """).rows
      |> Enum.map(fn [table] -> table end)

    assert referenced_tables == ["ledger_mutation_groups", "ledger_mutation_groups", "tenants"]
  end

  test "retired LedgerCI control-plane and coverage tables are absent" do
    relations =
      Repo.query!(
        "SELECT name, to_regclass('public.' || name) FROM unnest($1::text[]) AS name",
        [@retired_tables]
      ).rows

    assert Enum.all?(relations, fn [_name, relation] -> is_nil(relation) end)

    functions =
      Repo.query!("""
      SELECT proname
      FROM pg_proc
      WHERE proname IN (
        'ledger_evidence_reject_updates',
        'ledger_certifications_preserve_identity',
        'ledger_certifications_require_attested_evidence',
        'verify_mutation_coverage_boundary_count',
        'prevent_post_hoc_mutation_coverage_boundary_append'
      )
      """).rows

    assert functions == []
  end

  test "mutation groups have no environment or remote-evidence runtime shape" do
    columns =
      Repo.query!("""
      SELECT column_name
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'ledger_mutation_groups'
        AND column_name IN ('ledger_environment_id', 'ledger_evidence_id')
      """).rows

    assert columns == []

    constraints =
      Repo.query!("""
      SELECT conname, pg_get_constraintdef(oid)
      FROM pg_constraint
      WHERE conname IN (
        'ledger_mutation_groups_kind_check',
        'ledger_mutation_groups_executor_kind_check',
        'ledger_mutation_groups_workspace_check',
        'ledger_mutation_groups_repair_check'
      )
      """).rows
      |> Map.new(fn [name, definition] -> {name, definition} end)

    refute constraints["ledger_mutation_groups_kind_check"] =~ "workspace"
    refute constraints["ledger_mutation_groups_executor_kind_check"] =~ "workspace"
    assert constraints["ledger_mutation_groups_workspace_check"] =~ "workspace"
    assert constraints["ledger_mutation_groups_repair_check"] =~ "incident_id IS NOT NULL"
    refute constraints["ledger_mutation_groups_repair_check"] =~ "evidence"
  end

  test "a mutation group reference cannot cross tenants" do
    tenant_a = create_tenant!("provenance-cross-a")
    group_id = insert_group!(tenant_a.id)
    tenant_b = create_tenant!("provenance-cross-b")

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn -> insert_rejected_mutation!(tenant_b.id, group_id) end,
          mode: :savepoint
        )
      end

    assert error.postgres.code == :raise_exception
    assert error.postgres.message =~ "Mutation group does not exist for tenant"
  end

  test "finalization seals group membership and origin fields" do
    tenant = create_tenant!("provenance-sealed")
    group_id = insert_group!(tenant.id)

    Repo.query!(
      """
      UPDATE ledger_mutation_groups
      SET status = 'committed', finalized_at = now(), updated_at = now()
      WHERE tenant_id = $1 AND id = $2
      """,
      [Ecto.UUID.dump!(tenant.id), Ecto.UUID.dump!(group_id)]
    )

    append_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn -> insert_rejected_mutation!(tenant.id, group_id) end,
          mode: :savepoint
        )
      end

    assert append_error.postgres.code == :raise_exception
    assert append_error.postgres.message =~ "Cannot append mutation to finalized group"

    origin_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            Repo.query!(
              "UPDATE ledger_mutation_groups SET executor_version = 'forged' WHERE id = $1",
              [Ecto.UUID.dump!(group_id)]
            )
          end,
          mode: :savepoint
        )
      end

    assert origin_error.postgres.code == :raise_exception
    assert origin_error.postgres.message =~ "origin fields are immutable"
  end

  test "retired Stripe connector claims cannot reopen sealed mutation groups" do
    tenant = create_tenant!("provenance-partial-resume")
    group = insert_connector_group!(tenant.id, :partial)

    assert_partial_resume_rejected!(group, nil)

    assert_partial_resume_rejected!(
      group,
      partial_resume_claim(%{group | id: Ecto.UUID.generate()})
    )

    assert_partial_resume_rejected!(
      group,
      partial_resume_claim(%{group | request_digest: String.duplicate("b", 64)})
    )

    assert_partial_resume_rejected!(
      group,
      partial_resume_claim(%{group | ingress_event_id: Ecto.UUID.generate()})
    )

    origin_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            Repo.query!(
              "UPDATE ledger_mutation_groups SET request_digest = $1 WHERE id = $2",
              [String.duplicate("c", 64), Ecto.UUID.dump!(group.id)]
            )
          end,
          mode: :savepoint
        )
      end

    assert origin_error.postgres.message =~ "origin fields are immutable"

    assert_partial_resume_rejected!(group, partial_resume_claim(group))

    committed_group = insert_connector_group!(tenant.id, :committed)
    assert_partial_resume_rejected!(committed_group, partial_resume_claim(committed_group))

    failed_group = insert_connector_group!(tenant.id, :failed)
    assert_partial_resume_rejected!(failed_group, partial_resume_claim(failed_group))
  end

  test "mutation rows are append-only and reject malformed hashes" do
    tenant = create_tenant!("provenance-immutable")
    group_id = insert_group!(tenant.id)
    mutation_id = insert_rejected_mutation!(tenant.id, group_id)

    update_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            Repo.query!("UPDATE canonical_mutations SET reason_code = 'forged' WHERE id = $1", [
              Ecto.UUID.dump!(mutation_id)
            ])
          end,
          mode: :savepoint
        )
      end

    assert update_error.postgres.code == :raise_exception
    assert update_error.postgres.message =~ "immutable"

    malformed_group_id = insert_group!(tenant.id)

    malformed_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            insert_rejected_mutation!(tenant.id, malformed_group_id,
              command_digest: "not-a-digest"
            )
          end,
          mode: :savepoint
        )
      end

    assert malformed_error.postgres.code == :check_violation
  end

  test "historical canonical version document types are immutable" do
    tenant = create_tenant!("provenance-version-document-type-immutable")
    version_id = Ecto.UUID.generate()

    Repo.query!(
      """
      INSERT INTO canonical_versions
        (id, tenant_id, document_id, document_type, currency, total_amount,
         document_date, recorded_at, payload_hash, payload, latest,
         version_sequence, provenance_coverage_state,
         provenance_coverage_reason, inserted_at, updated_at)
      VALUES
        ($1, $2, $3, 'vendor_bill', 'USD', 1, current_date, now(),
         $4, '{}'::jsonb, true, 1, 'unsupported',
         'mutation_context_not_propagated', now(), now())
      """,
      [
        Ecto.UUID.dump!(version_id),
        Ecto.UUID.dump!(tenant.id),
        Ecto.UUID.dump!(Ecto.UUID.generate()),
        @digest
      ]
    )

    update_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            Repo.query!(
              """
              UPDATE canonical_versions
              SET document_type = 'finance.vendor_bill'
              WHERE id = $1
              """,
              [Ecto.UUID.dump!(version_id)]
            )
          end,
          mode: :savepoint
        )
      end

    assert update_error.postgres.code == :raise_exception
    assert update_error.postgres.message =~ "immutable field: document_type"

    coverage_error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            Repo.query!(
              """
              UPDATE canonical_versions
              SET provenance_coverage_state = 'legacy_unattributed',
                  provenance_coverage_reason = NULL
              WHERE id = $1
              """,
              [Ecto.UUID.dump!(version_id)]
            )
          end,
          mode: :savepoint
        )
      end

    assert coverage_error.postgres.code == :raise_exception
    assert coverage_error.postgres.message =~ "immutable canonical version provenance coverage"
  end

  test "document-type transition trigger rejects an unauthenticated command link" do
    tenant = create_tenant!("provenance-transition-trigger")
    document_id = Ecto.UUID.generate()
    base_id = insert_canonical_version!(tenant.id, document_id, "vendor_bill")
    group_id = insert_group!(tenant.id)

    command = %{
      "codec" => "mutation_provenance.document_type_transition",
      "codec_version" => 1,
      "document_id" => Ecto.UUID.generate(),
      "expected_base_content_hash" => @digest,
      "expected_base_version_id" => base_id,
      "from_document_type" => "vendor_bill",
      "observed_document_type" => "vendor_bill",
      "operation" => "document_type_transition",
      "resource_id" => "vendor_bill",
      "to_document_type" => "finance.vendor_bill"
    }

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            insert_linked_mutation!(
              tenant.id,
              group_id,
              document_id,
              base_id,
              "finance.vendor_bill",
              "document_type_transition",
              command
            )
          end,
          mode: :savepoint
        )
      end

    assert error.postgres.code == :raise_exception
    assert error.postgres.message =~ "transition link is not authenticated"
  end

  test "document-type transition trigger rejects ordinary mutations with mismatched base types" do
    tenant = create_tenant!("provenance-type-mismatch-trigger")
    document_id = Ecto.UUID.generate()
    base_id = insert_canonical_version!(tenant.id, document_id, "vendor_bill")
    group_id = insert_group!(tenant.id)

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            insert_linked_mutation!(
              tenant.id,
              group_id,
              document_id,
              base_id,
              "finance.vendor_bill",
              "replace",
              %{"codec" => "test", "codec_version" => 1}
            )
          end,
          mode: :savepoint
        )
      end

    assert error.postgres.code == :raise_exception
    assert error.postgres.message =~ "document type does not match its versions"
  end

  test "version occurrence indexes separate legacy dedupe from provenance identity" do
    indexes =
      Repo.query!("""
      SELECT indexname, indexdef
      FROM pg_indexes
      WHERE tablename = 'canonical_versions'
        AND indexname IN (
          'canonical_versions_version_hash_index',
          'canonical_versions_mutation_index',
          'cd_versions_latest_unique',
          'cd_versions_version_hash_unique'
        )
      """).rows
      |> Map.new(fn [name, definition] -> {name, definition} end)

    refute Map.has_key?(indexes, "cd_versions_version_hash_unique")
    assert indexes["canonical_versions_version_hash_index"] =~ "mutation_id IS NULL"
    assert indexes["canonical_versions_mutation_index"] =~ "mutation_id IS NOT NULL"
    assert indexes["cd_versions_latest_unique"] =~ "WHERE (latest = true)"
  end

  test "version to mutation reference is tenant-qualified and deferred" do
    assert [[true, true, 2]] =
             Repo.query!("""
             SELECT condeferrable, condeferred, array_length(conkey, 1)
             FROM pg_constraint
             WHERE conname = 'canonical_versions_mutation_fkey'
             """).rows

    assert [[true, true], [true, true]] =
             Repo.query!("""
             SELECT tgdeferrable, tginitdeferred
             FROM pg_trigger
             WHERE tgname IN (
               'verify_canonical_version_mutation_link',
               'verify_canonical_mutation_version_link'
             )
             ORDER BY tgname
             """).rows
  end

  test "mutation rows stamp positive digest codec versions" do
    columns =
      Repo.query!("""
      SELECT column_name, column_default, is_nullable
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'canonical_mutations'
        AND column_name IN (
          'component_digest_codec_version',
          'intent_digest_codec_version',
          'mutation_digest_codec_version'
        )
      ORDER BY column_name
      """).rows

    assert columns == [
             ["component_digest_codec_version", "1", "NO"],
             ["intent_digest_codec_version", "2", "NO"],
             ["mutation_digest_codec_version", "2", "NO"]
           ]

    assert [[constraint]] =
             Repo.query!("""
             SELECT pg_get_constraintdef(oid)
             FROM pg_constraint
             WHERE conname = 'canonical_mutations_digest_codec_check'
             """).rows

    assert constraint =~ "component_digest_codec_version > 0"
    assert constraint =~ "intent_digest_codec_version > 0"
    assert constraint =~ "mutation_digest_codec_version > 0"
  end

  defp create_tenant!(slug) do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    Platform.create_tenant!(
      %{id: tenant_id, name: slug, slug: "#{slug}-#{System.unique_integer([:positive])}"},
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp insert_group!(tenant_id) do
    group_id = Ecto.UUID.generate()
    key_hash = :crypto.hash(:sha256, group_id) |> Base.encode16(case: :lower)

    Repo.put_tenant(tenant_id)

    Repo.query!(
      """
      INSERT INTO ledger_mutation_groups
        (id, tenant_id, schema_version, group_kind, status, initiator_kind,
         executor_kind, executor_id, executor_version, executor_digest,
         idempotency_scope, idempotency_key_hash, request_digest, origin_digest,
         accepted_at, inserted_at, updated_at)
      VALUES
        ($1, $2, 1, 'system', 'open', 'system', 'system', 'test-worker',
         'v1', 'sha256:test', 'test-group', $3, $3, $3, now(), now(), now())
      """,
      [Ecto.UUID.dump!(group_id), Ecto.UUID.dump!(tenant_id), key_hash]
    )

    group_id
  end

  defp insert_connector_group!(tenant_id, status)
       when status in [:partial, :failed, :committed] do
    group = %{
      id: Ecto.UUID.generate(),
      ingress_event_id: Ecto.UUID.generate(),
      request_digest: :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
    }

    key_hash = :crypto.hash(:sha256, group.id) |> Base.encode16(case: :lower)
    Repo.put_tenant(tenant_id)

    Repo.query!(
      """
      INSERT INTO ledger_mutation_groups
        (id, tenant_id, schema_version, group_kind, status, initiator_kind,
         initiator_id, executor_kind, executor_id, executor_version, executor_digest,
         connector_key, connector_connection_id, extension_id, extension_version_id,
         extension_digest, stream, ingress_event_id, provider, idempotency_scope,
         idempotency_key_hash, request_digest, origin_digest, accepted_at,
         finalized_at, inserted_at, updated_at)
      VALUES
        ($1, $2, 1, 'connector', 'open', 'provider', 'acct_test', 'connector',
         'test-connector-executor',
         'v1', $4, 'stripe', $3, $3, $3, $4, 'events', $5, 'stripe',
         'connector-webhook:test', $6, $7, $7, now(), NULL, now(), now())
      """,
      [
        Ecto.UUID.dump!(group.id),
        Ecto.UUID.dump!(tenant_id),
        Ecto.UUID.dump!(Ecto.UUID.generate()),
        @digest,
        group.ingress_event_id,
        key_hash,
        group.request_digest
      ]
    )

    Repo.query!(
      """
      UPDATE ledger_mutation_groups
      SET status = $1, finalized_at = now(), updated_at = now()
      WHERE id = $2
      """,
      [Atom.to_string(status), Ecto.UUID.dump!(group.id)]
    )

    group
  end

  defp assert_partial_resume_rejected!(group, claim) do
    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(
          fn ->
            set_partial_resume_claim(claim)

            Repo.query!(
              """
              UPDATE ledger_mutation_groups
              SET status = 'open', finalized_at = NULL, updated_at = now()
              WHERE id = $1
              """,
              [Ecto.UUID.dump!(group.id)]
            )
          end,
          mode: :savepoint
        )
      end

    assert error.postgres.message =~ "Invalid ledger mutation group finalization"
  end

  defp set_partial_resume_claim(claim) when is_binary(claim) do
    Repo.query!(
      "SELECT set_config('app.provenance_partial_resume_claim', $1, true)",
      [claim]
    )
  end

  defp set_partial_resume_claim(_absent), do: :ok

  defp partial_resume_claim(group) do
    Enum.join([group.id, group.request_digest, group.ingress_event_id], ":")
  end

  defp insert_rejected_mutation!(tenant_id, group_id, opts \\ []) do
    mutation_id = Ecto.UUID.generate()
    command_digest = Keyword.get(opts, :command_digest, @digest)

    Repo.put_tenant(tenant_id)

    Repo.query!(
      """
      INSERT INTO canonical_mutations
        (id, tenant_id, schema_version, mutation_group_id, group_ordinal,
         document_type, target_locator, target_locator_digest, operation,
         outcome, reason_code, command_codec_version, event_idempotency_scope,
         event_idempotency_key_hash, command, command_digest, read_set,
         write_set, read_set_digest, write_set_digest, replayability,
         replayability_reason, intent_digest, mutation_digest, accepted_at,
         inserted_at)
      VALUES
        ($1, $2, 1, $3, 1, 'finance.expense', '{}'::jsonb, $4, 'create',
         'rejected', 'invalid_payload', 1, 'test-item', $4, '{}'::jsonb, $5,
         '{}'::jsonb, '{}'::jsonb, $4, $4, 'unsupported',
         'command_codec_not_registered', $4, $4, now(), now())
      """,
      [
        Ecto.UUID.dump!(mutation_id),
        Ecto.UUID.dump!(tenant_id),
        Ecto.UUID.dump!(group_id),
        @digest,
        command_digest
      ]
    )

    mutation_id
  end

  defp insert_canonical_version!(tenant_id, document_id, document_type) do
    version_id = Ecto.UUID.generate()

    Repo.put_tenant(tenant_id)

    Repo.query!(
      """
      INSERT INTO canonical_versions
        (id, tenant_id, document_id, document_type, currency, total_amount,
         document_date, recorded_at, payload_hash, payload, latest,
         version_sequence, provenance_coverage_state,
         provenance_coverage_reason, inserted_at, updated_at)
      VALUES
        ($1, $2, $3, $4, 'USD', 1, current_date, now(),
         $5, '{}'::jsonb, true, 1, 'unsupported',
         'mutation_context_not_propagated', now(), now())
      """,
      [
        Ecto.UUID.dump!(version_id),
        Ecto.UUID.dump!(tenant_id),
        Ecto.UUID.dump!(document_id),
        document_type,
        @digest
      ]
    )

    version_id
  end

  defp insert_linked_mutation!(
         tenant_id,
         group_id,
         document_id,
         base_id,
         document_type,
         operation,
         command
       ) do
    mutation_id = Ecto.UUID.generate()

    Repo.put_tenant(tenant_id)

    Repo.query!(
      """
      INSERT INTO canonical_mutations
        (id, tenant_id, schema_version, mutation_group_id, group_ordinal,
         document_type, document_id, document_sequence, target_locator,
         target_locator_digest, operation, expected_base_version_id,
         expected_base_content_hash, outcome, reason_code, command_codec_version,
         event_idempotency_scope, event_idempotency_key_hash, command,
         command_digest, read_set, write_set, read_set_digest, write_set_digest,
         replayability, replayability_reason, intent_digest, mutation_digest,
         accepted_at, inserted_at)
      VALUES
        ($1, $2, 1, $3, 1, $4, $5, 1, $6, $7, $8, $9, $7, 'rejected',
         'invalid_payload', 1, 'document-type-trigger-test', $7, $10, $7,
         '{}'::jsonb, '{}'::jsonb, $7, $7, 'unsupported',
         'command_codec_not_registered', $7, $7, now(), now())
      """,
      [
        Ecto.UUID.dump!(mutation_id),
        Ecto.UUID.dump!(tenant_id),
        Ecto.UUID.dump!(group_id),
        document_type,
        Ecto.UUID.dump!(document_id),
        %{"document_id" => document_id},
        @digest,
        operation,
        Ecto.UUID.dump!(base_id),
        command
      ]
    )

    Repo.query!("SET CONSTRAINTS verify_canonical_mutation_document_types IMMEDIATE")
    mutation_id
  end
end
