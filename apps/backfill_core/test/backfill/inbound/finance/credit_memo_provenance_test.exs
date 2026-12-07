# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CreditMemoProvenanceTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Inbound.Finance.{CreditMemoReactor, CreditMemoWorkflow}

  alias Backfill.Provenance.{
    CanonicalContent,
    DocumentTypeTransition,
    HookExecutionEvidence,
    MutationContext,
    MutationEventContext,
    StoredIntegrity
  }

  alias Backfill.Provenance.Adapters.CreditMemo, as: CreditMemoAdapter
  alias Backfill.Provenance.Codecs.CreditMemo, as: CreditMemoCodec
  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentEdge,
    DocumentLine,
    LedgerMutationGroup,
    PolicyRun
  }

  alias Backfill.Resources.Finance.{Account, CreditMemo, Invoice, JournalEntry}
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
          connection_id: "credit-memo-provenance-#{System.unique_integer([:positive])}",
          label: "Credit Memo Provenance",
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
          source_id: "credit-memo-revenue-#{System.unique_integer([:positive])}",
          name: "Credit Memo Revenue Without Code",
          type: "revenue",
          sub_type: "sales",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    Repo.with_tenant(tenant.id, fn ->
      assert {1, _} = Repo.update_all(where(Account, id: ^account.id), set: [code: nil])
    end)

    context = mutation_context(tenant.id, "credit-memo-resource-writer-test")

    actor =
      Actor.for_api_client(tenant,
        api_client_id: "credit-memo-provenance-test",
        api_client_name: "Credit Memo Provenance Test",
        scopes: ["finance:read", "finance:write"]
      )

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      TenantsFixtures.delete_committed_tenant!(tenant.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    %{tenant: tenant, connection: connection, account: account, actor: actor, context: context}
  end

  test "create, retry, no-op, and A to B to A retain reciprocal exact-base occurrences",
       context do
    a = payload(context.connection.id, context.account.id)
    event1 = event(context.context, 1, "create")
    first = process!(context, a, event1)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)
    memo1 = TenantRecords.get!(context.tenant.id, CreditMemo, first.document_id)

    assert version1.document_type == "finance.credit_memo"
    assert version1.mutation_id == mutation1.id
    assert mutation1.result_version_id == version1.id
    assert mutation1.result_content_hash == version1.canonical_content_hash
    assert mutation1.command_codec_version == 1
    assert mutation1.operation == :create
    assert Decimal.equal?(memo1.amount_applied, Decimal.new(0))
    assert Decimal.equal?(memo1.amount_remaining, Decimal.new(100))

    assert mutation1.command["application_projection"] == %{
             "amount_applied" => "0",
             "amount_remaining" => "100",
             "application_status" => "open",
             "edge_authority" => "not_claimed",
             "schema_version" => 1
           }

    assert mutation1.command["application_projection"] ==
             mutation1.read_set["application_projection"]

    retry = process!(context, a, event1)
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
      |> Map.put("amount_remaining", "125.00")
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
    assert length(policy_jobs(MapSet.new([version1.id, version2.id, version3.id]))) == 3

    assert {:ok, %{version: ^version3}} =
             StoredIntegrity.current_head(
               context.tenant.id,
               first.document_id,
               ["finance.credit_memo"]
             )
  end

  test "stable line and UUID account authority survive reorder, insert, delete, and tamper",
       context do
    assert TenantRecords.get!(context.tenant.id, Account, context.account.id).code == nil

    second_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: context.tenant.id,
          source_system: "manual",
          source_id: "credit-memo-revenue-two-#{System.unique_integer([:positive])}",
          name: "Second Credit Memo Revenue",
          type: "revenue",
          sub_type: "sales",
          active: true
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    lines = [
      line("provider-line-b", context.account.id, "40.00"),
      line("provider-line-a", second_account.id, "60.00")
    ]

    memo_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("lines", lines)

    first = process!(context, memo_payload, event(context.context, 1, "lines"))
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)
    mutation1 = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)

    assert Enum.map(version1.payload["lines"], & &1["line_key"]) == [
             "provider-line-a",
             "provider-line-b"
           ]

    assert Enum.map(mutation1.read_set["entity_reads"]["accounts"], & &1["id"]) ==
             Enum.sort([context.account.id, second_account.id])

    assert mutation1.command["entity_reads"] == mutation1.read_set["entity_reads"]
    assert mutation1.command["dependency_digest"] == mutation1.read_set["dependency_digest"]
    assert mutation1.command["hook_execution"] == mutation1.read_set["hook_execution"]
    assert HookExecutionEvidence.authenticates_stored?(mutation1.command, mutation1.read_set, 1)

    reordered_payload = Map.put(memo_payload, "lines", Enum.reverse(lines))

    reordered =
      process!(
        context,
        reordered_payload,
        event(context.context, 2, "reorder", version1)
      )

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, reordered.document_version_id)

    replacement_lines = [
      line("provider-line-a", second_account.id, "55.00"),
      line("provider-line-c", context.account.id, "45.00")
    ]

    replaced_payload = Map.put(memo_payload, "lines", replacement_lines)

    replaced =
      process!(
        context,
        replaced_payload,
        event(context.context, 3, "replace-lines", version2)
      )

    mutation3 = TenantRecords.get!(context.tenant.id, CanonicalMutation, replaced.mutation_id)

    assert Enum.map(mutation3.write_set["lines"], fn change ->
             {change["line_key"], change["operation"]}
           end) == [
             {"provider-line-a", "update"},
             {"provider-line-b", "remove"},
             {"provider-line-c", "add"}
           ]

    tampered =
      put_in(
        mutation1.command,
        ["entity_reads", "accounts", Access.at(0), "id"],
        Ecto.UUID.generate()
      )

    assert {:unsupported, "credit_memo_dependency_evidence_invalid"} =
             CreditMemoCodec.classify(tampered)

    missing_account =
      context.connection.id
      |> payload(Ecto.UUID.generate())
      |> Map.put("memo_id", "credit-memo-missing-account")
      |> Map.put("source_id", "credit-memo-missing-account")

    missing_context = mutation_context(context.tenant.id, "missing-credit-memo-account")

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        missing_account,
        trusted_opts(missing_context, event(missing_context, 1, "missing-account"))
      ),
      "credit_memo_account_dependency_invalid"
    )
  end

  test "account UUID case is canonical for hashing, dependency reads, retry, and no-op",
       context do
    memo_payload =
      context.connection.id
      |> payload(String.upcase(context.account.id))
      |> Map.put("memo_id", "credit-memo-uppercase-account")
      |> Map.put("source_id", "credit-memo-uppercase-account")

    mutation_event = event(context.context, 1, "uppercase-account")
    first = process!(context, memo_payload, mutation_event)

    lowercase_payload =
      put_in(
        memo_payload,
        ["lines", Access.at(0), "account_id"],
        String.downcase(context.account.id)
      )

    retried = process!(context, lowercase_payload, mutation_event)

    assert retried.document_version_id == first.document_version_id
    assert retried.mutation_id == first.mutation_id

    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    equal =
      process!(
        context,
        lowercase_payload,
        event(context.context, 2, "lowercase-account", version)
      )

    assert equal.mutation_outcome == :no_op
    assert equal.document_version_id == first.document_version_id
    assert count(CanonicalVersion, context.tenant.id, first.document_id) == 1

    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, first.mutation_id)

    assert get_in(version.payload, ["lines", Access.at(0), "account_id"]) ==
             context.account.id

    assert get_in(mutation.read_set, ["entity_reads", "accounts", Access.at(0), "id"]) ==
             context.account.id
  end

  test "customer identity and accepted address snapshot are authenticated reciprocally",
       context do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "credit-memo-customer-#{System.unique_integer([:positive])}",
            "name" => "Credit Memo Customer",
            "billing_address" => %{
              "line1" => "500 Atomic Way",
              "city" => "Austin",
              "state" => "TX",
              "postal_code" => "78701",
              "country" => "United States",
              "country_code" => "US"
            }
          }
        },
        tenant: context.tenant.id
      )

    customer_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("customer_id", customer.id)

    result =
      process!(
        context,
        customer_payload,
        event(context.context, 1, "customer")
      )

    memo = TenantRecords.get!(context.tenant.id, CreditMemo, result.document_id)
    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id)
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)

    assert memo.customer_id == customer.id
    assert memo.billing_state == "TX"
    assert memo.billing_country_code == "US"
    assert memo.billing_address["line1"] == "500 Atomic Way"
    assert version.payload["billing_address"] == memo.billing_address

    assert %{
             "entity" => "customer",
             "id" => customer_id,
             "reference_domain" => "id",
             "tenant_id" => tenant_id
           } = mutation.read_set["entity_reads"]["customer"]

    assert customer_id == customer.id
    assert tenant_id == context.tenant.id
    assert mutation.command["entity_reads"] == mutation.read_set["entity_reads"]

    correction_payload =
      customer_payload
      |> Map.delete("approval_status")
      |> Map.delete("subtotal")
      |> Map.delete("tax_amount")
      |> Map.delete("discount_amount")
      |> Map.delete("billing_address")
      |> Map.delete("shipping_address")
      |> Map.delete("billing_state")
      |> Map.delete("billing_country_code")
      |> Map.put("memo", "correction preserves server-owned snapshots")

    corrected =
      process!(
        context,
        correction_payload,
        event(context.context, 2, "correction", version),
        command_action: :update
      )

    corrected_memo = TenantRecords.get!(context.tenant.id, CreditMemo, corrected.document_id)

    corrected_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, corrected.document_version_id)

    corrected_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, corrected.mutation_id)

    assert corrected_memo.approval_status == memo.approval_status
    assert corrected_memo.billing_address == memo.billing_address
    assert corrected_memo.billing_state == memo.billing_state
    assert corrected_memo.billing_country_code == memo.billing_country_code
    assert Decimal.equal?(corrected_memo.subtotal, memo.subtotal)
    assert Decimal.equal?(corrected_memo.tax_amount, memo.tax_amount)
    assert Decimal.equal?(corrected_memo.discount_amount, memo.discount_amount)
    assert corrected_version.payload["billing_address"] == version.payload["billing_address"]

    changed_paths = Enum.map(corrected_mutation.write_set["header"], & &1["path"])
    refute "/approval_status" in changed_paths
    refute "/billing_address" in changed_paths
    refute "/subtotal" in changed_paths
  end

  test "source customer identity is connector-scoped and never resolved by display name",
       context do
    other_connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "credit-memo-other-#{System.unique_integer([:positive])}",
          label: "Other Credit Memo Connection",
          enabled: true,
          config: %{}
        },
        tenant: context.tenant.id
      )

    source_id = "shared-customer-source"

    {:ok, target} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "connection_id" => context.connection.id,
            "source_system" => "api",
            "source_id" => source_id,
            "name" => "Scoped Customer"
          }
        },
        tenant: context.tenant.id
      )

    {:ok, _other_connection_customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "connection_id" => other_connection.id,
            "source_system" => "api",
            "source_id" => source_id,
            "name" => "Other Connector Customer"
          }
        },
        tenant: context.tenant.id
      )

    {:ok, _name_collision} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "connection_id" => context.connection.id,
            "source_system" => "api",
            "source_id" => "different-source-id",
            "name" => source_id
          }
        },
        tenant: context.tenant.id
      )

    scoped_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("customer_id", source_id)

    result = process!(context, scoped_payload, event(context.context, 1, "scoped-customer"))
    memo = TenantRecords.get!(context.tenant.id, CreditMemo, result.document_id)
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)
    customer_read = mutation.read_set["entity_reads"]["customer"]

    assert memo.customer_id == target.id
    assert customer_read["id"] == target.id
    assert customer_read["reference"] == source_id
    assert customer_read["reference_domain"] == "source_locator"
    assert customer_read["source_system"] == "api"
    assert customer_read["connection_id"] == context.connection.id

    name_context = mutation_context(context.tenant.id, "credit-memo-customer-name")

    name_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("memo_id", "credit-memo-customer-name")
      |> Map.put("source_id", "credit-memo-customer-name")
      |> Map.put("customer_id", target.name)

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        name_payload,
        trusted_opts(name_context, event(name_context, 1, "name-only"))
      ),
      "credit_memo_customer_dependency_missing"
    )
  end

  test "submit, approve, application projection, void, delete, and rejection are explicit",
       context do
    base_payload = payload(context.connection.id, context.account.id)
    created = process!(context, base_payload, event(context.context, 1, "create"))

    version1 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

    submitted =
      process!(
        context,
        base_payload,
        event(context.context, 2, "submit", version1),
        semantic_action: :submit
      )

    version2 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, submitted.document_version_id)

    mutation2 = TenantRecords.get!(context.tenant.id, CanonicalMutation, submitted.mutation_id)
    assert version2.payload["approval_status"] == "pending_approval"
    assert version2.payload["submitted_at"] == DateTime.to_iso8601(@accepted_at)
    assert mutation2.command_codec_version == 3
    assert mutation2.operation == :patch

    assert get_in(mutation2.command, [
             "hook_execution",
             "selection",
             "execution_surface"
           ]) == "not_hook_capable"

    approved =
      process!(
        context,
        base_payload,
        event(context.context, 3, "approve", version2),
        semantic_action: :approve
      )

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, approved.document_version_id)

    assert version3.payload["approval_status"] == "approved"
    assert version3.payload["approved_at"] == DateTime.to_iso8601(@accepted_at)
    assert version3.payload["approved_by"] == "api"

    applied_payload =
      base_payload
      |> Map.put("approval_status", "approved")
      |> Map.put("amount_applied", "40.00")
      |> Map.put("amount_remaining", "60.00")
      |> Map.put("application_status", "partially_applied")

    applied =
      process!(
        context,
        applied_payload,
        event(context.context, 4, "apply-root-projection", version3),
        semantic_action: :update_application_balance
      )

    version4 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, applied.document_version_id)

    mutation4 = TenantRecords.get!(context.tenant.id, CanonicalMutation, applied.mutation_id)
    assert version4.payload["amount_applied"] == "40"
    assert version4.payload["amount_remaining"] == "60"
    assert version4.payload["application_status"] == "partially_applied"
    assert mutation4.command_codec_version == 5
    assert mutation4.command["application_projection"]["edge_authority"] == "not_claimed"
    refute Map.has_key?(mutation4.command["application_projection"], "invoice_children")
    refute Map.has_key?(mutation4.command["application_projection"], "application_edges")

    voided =
      process!(
        context,
        applied_payload,
        event(context.context, 5, "void", version4),
        semantic_action: :void
      )

    version5 = TenantRecords.get!(context.tenant.id, CanonicalVersion, voided.document_version_id)
    mutation5 = TenantRecords.get!(context.tenant.id, CanonicalMutation, voided.mutation_id)
    assert version5.version_type == :tombstone
    assert version5.payload["approval_status"] == "void"
    assert mutation5.operation == :void
    assert mutation5.command_codec_version == 4

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        applied_payload,
        trusted_opts(context.context, event(context.context, 6, "already-void", version5)) ++
          [semantic_action: :void]
      ),
      "credit memo is already voided"
    )

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        applied_payload,
        trusted_opts(context.context, event(context.context, 6, "illegal-reject", version5)) ++
          [semantic_action: :reject]
      ),
      "can only reject pending credit memos"
    )

    destroy_context = mutation_context(context.tenant.id, "credit-memo-destroy")

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        applied_payload,
        trusted_opts(
          destroy_context,
          event(destroy_context, 1, "destroy", version5)
        ) ++ [semantic_action: :destroy]
      ),
      "credit_memo_physical_destroy_forbidden"
    )

    assert {:error, :credit_memo_application_edge_authority_required} =
             CreditMemoAdapter.semantic_action(
               context.tenant,
               TenantRecords.get!(context.tenant.id, CreditMemo, created.document_id),
               :refresh_ingest_application_balance,
               nil,
               applied_payload,
               []
             )

    delete_context = mutation_context(context.tenant.id, "credit-memo-delete")

    delete_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("memo_id", "credit-memo-delete")
      |> Map.put("source_id", "credit-memo-delete")

    delete_created =
      process!(
        %{context | context: delete_context},
        delete_payload,
        event(delete_context, 1, "create")
      )

    delete_base =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, delete_created.document_version_id)

    deleted =
      process!(
        %{context | context: delete_context},
        delete_payload,
        event(delete_context, 2, "delete", delete_base),
        semantic_action: :delete
      )

    deleted_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, deleted.document_version_id)

    deleted_mutation =
      TenantRecords.get!(context.tenant.id, CanonicalMutation, deleted.mutation_id)

    assert deleted_version.version_type == :tombstone
    assert deleted_mutation.operation == :tombstone
    assert deleted_mutation.command["semantic_action"] == "delete"

    reject_context = mutation_context(context.tenant.id, "credit-memo-reject")

    reject_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("memo_id", "credit-memo-reject")
      |> Map.put("source_id", "credit-memo-reject")

    reject_created =
      process!(
        %{context | context: reject_context},
        reject_payload,
        event(reject_context, 1, "create")
      )

    reject_version1 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, reject_created.document_version_id)

    reject_submitted =
      process!(
        %{context | context: reject_context},
        reject_payload,
        event(reject_context, 2, "submit", reject_version1),
        semantic_action: :submit
      )

    reject_version2 =
      TenantRecords.get!(
        context.tenant.id,
        CanonicalVersion,
        reject_submitted.document_version_id
      )

    rejected =
      process!(
        %{context | context: reject_context},
        reject_payload,
        event(reject_context, 3, "reject", reject_version2),
        semantic_action: :reject
      )

    rejected_version =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, rejected.document_version_id)

    assert rejected_version.payload["approval_status"] == "rejected"

    assert TenantRecords.get!(context.tenant.id, CanonicalMutation, rejected.mutation_id).command_codec_version ==
             3

    version_ids =
      MapSet.new([version1.id, version2.id, version3.id, version4.id, version5.id])

    assert count(CanonicalVersion, context.tenant.id, created.document_id) == 5
    assert count(CanonicalMutation, context.tenant.id, created.document_id) == 5
    assert length(policy_jobs(version_ids)) == 5
  end

  test "changed intent, forged/stale base, locator mismatch, and tenant mixing fail closed",
       context do
    base_payload = payload(context.connection.id, context.account.id)
    event1 = event(context.context, 1, "create")
    first = process!(context, base_payload, event1)
    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        Map.put(base_payload, "memo", "changed same event"),
        trusted_opts(context.context, event1)
      ),
      "event_idempotency_conflict"
    )

    forged =
      MutationEventContext.new!(context.context,
        event_idempotency_scope: "#{context.context.idempotency_scope}:credit_memo",
        group_ordinal: 2,
        event_idempotency_key: "forged",
        expected_base_version_id: version1.id,
        expected_base_content_hash: String.duplicate("f", 64)
      )

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        Map.put(base_payload, "memo", "forged"),
        trusted_opts(context.context, forged)
      ),
      "expected_base_content_hash_mismatch"
    )

    changed_payload = Map.put(base_payload, "memo", "accepted")
    second = process!(context, changed_payload, event(context.context, 2, "update", version1))
    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        Map.put(base_payload, "memo", "stale"),
        trusted_opts(context.context, event(context.context, 3, "stale", version1))
      ),
      "stale_expected_base"
    )

    mismatched_locator =
      base_payload
      |> Map.put("memo_id", "different-credit-memo")
      |> Map.put("source_id", "different-credit-memo")

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        mismatched_locator,
        trusted_opts(context.context, event(context.context, 4, "locator", version2))
      ),
      "expected_base_target_missing"
    )

    other_tenant = TenantsFixtures.tenant_fixture()
    on_exit(fn -> TenantsFixtures.delete_committed_tenant!(other_tenant.id) end)
    other_context = mutation_context(other_tenant.id, "credit-memo-wrong-tenant")

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        base_payload,
        trusted_opts(other_context, event(other_context, 1, "wrong-tenant"))
      ),
      "tenant_mismatch"
    )

    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, version2.id).latest
    assert count(CanonicalVersion, context.tenant.id, first.document_id) == 2
  end

  test "no-head state and attempted multi-head corruption fail closed", context do
    no_head_context = mutation_context(context.tenant.id, "credit-memo-no-head")

    no_head_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("memo_id", "credit-memo-no-head")
      |> Map.put("source_id", "credit-memo-no-head")

    CreditMemo
    |> Ash.Changeset.for_create(:ingest, %{
      tenant_id: context.tenant.id,
      connection_id: context.connection.id,
      source_system: "api",
      source_id: "credit-memo-no-head",
      document_number: "CM-NO-HEAD",
      customer_id: nil,
      status: "open",
      approval_status: "draft",
      currency: "USD",
      total_amount: "100",
      document_date: "2026-07-26",
      effective_date: "2026-07-26",
      issued_at: "2026-07-26T00:00:00Z",
      metadata: %{}
    })
    |> Ash.create!(tenant: context.tenant.id, authorize?: false)

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        no_head_payload,
        trusted_opts(no_head_context, event(no_head_context, 1, "no-head"))
      ),
      "expected_base_required"
    )

    multi_context = mutation_context(context.tenant.id, "credit-memo-multi-head")

    multi_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("memo_id", "credit-memo-multi-head")
      |> Map.put("source_id", "credit-memo-multi-head")

    first =
      process!(
        %{context | context: multi_context},
        multi_payload,
        event(multi_context, 1, "create")
      )

    version1 = TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

    second =
      process!(
        %{context | context: multi_context},
        Map.put(multi_payload, "memo", "second head"),
        event(multi_context, 2, "update", version1)
      )

    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)

    assert_raise Postgrex.Error, ~r/cd_versions_latest_unique/, fn ->
      Repo.with_tenant(context.tenant.id, fn ->
        CanonicalVersion
        |> where([version], version.id == ^version1.id)
        |> Repo.update_all(set: [latest: true])
      end)
    end

    refute TenantRecords.get!(context.tenant.id, CanonicalVersion, version1.id).latest
    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, version2.id).latest
  end

  @tag :production_shaped
  test "concurrent commands on one exact head serialize to one winner and one stale rejection",
       context do
    base_payload = payload(context.connection.id, context.account.id)
    created = process!(context, base_payload, event(context.context, 1, "create"))
    base = TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)
    :ok = Sandbox.checkin(Repo)

    attempts =
      [{"credit-memo-concurrent-a", "concurrent-a"}, {"credit-memo-concurrent-b", "concurrent-b"}]
      |> Enum.map(fn {key, memo} ->
        mutation_context = mutation_context(context.tenant.id, key)

        Task.async(fn ->
          CreditMemoWorkflow.process(
            context.tenant,
            Map.put(base_payload, "memo", memo),
            trusted_opts(
              mutation_context,
              event(mutation_context, 1, key, base)
            )
          )
        end)
      end)
      |> Task.await_many(15_000)

    assert Enum.count(attempts, &match?({:ok, _result}, &1)) == 1, inspect(attempts)
    assert Enum.count(attempts, &match?({:error, _reason}, &1)) == 1, inspect(attempts)

    assert inspect(Enum.find(attempts, &match?({:error, _reason}, &1))) =~
             "stale_expected_base"

    assert count(CanonicalVersion, context.tenant.id, created.document_id) == 2
    assert count(CanonicalMutation, context.tenant.id, created.document_id) == 3
  end

  test "policy failure rolls back root, version, lines, mutation, job, and group", context do
    memo_payload = payload(context.connection.id, context.account.id)

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        memo_payload,
        trusted_opts(context.context, event(context.context, 1, "rollback")) ++
          [policy_enqueue_fun: fn _version, _tenant_id -> {:error, :injected_failure} end]
      ),
      "injected_failure"
    )

    assert TenantRecords.count(
             context.tenant.id,
             where(CreditMemo, source_id: ^memo_payload["source_id"])
           ) == 0

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(context.tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(context.tenant.id, DocumentLine) == 0
    assert TenantRecords.count(context.tenant.id, LedgerMutationGroup) == 0
    assert policy_jobs(MapSet.new()) == []
  end

  test "legacy credit_memo history transitions append-only before an authenticated write",
       context do
    memo_payload = payload(context.connection.id, context.account.id)

    assert {:ok, legacy_result} =
             Reactor.run(CreditMemoReactor, %{
               tenant: context.tenant,
               payload: memo_payload
             })

    memo = TenantRecords.get!(context.tenant.id, CreditMemo, legacy_result.document_id)

    legacy =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy_result.document_version_id)

    assert legacy.document_type == "credit_memo"
    original = immutable_version_evidence(legacy)
    policy_count = length(policy_jobs(MapSet.new([legacy.id])))

    transition_context = mutation_context(context.tenant.id, "credit-memo-type-transition")

    assert {:ok, transition_event} =
             DocumentTypeTransition.event_context(
               transition_context,
               memo.id,
               "credit_memo",
               "transition"
             )

    assert {:ok, transition} =
             DocumentTypeTransition.transition(
               context.tenant,
               memo.id,
               "credit_memo",
               transition_context,
               transition_event
             )

    assert immutable_version_evidence(
             TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
           ) == original

    refute TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id).latest
    assert transition.version.document_type == "finance.credit_memo"
    assert transition.version.parent_version_id == legacy.id
    assert transition.version.payload == legacy.payload
    assert transition.version.payload_hash == legacy.payload_hash
    assert transition.mutation.expected_base_version_id == legacy.id
    assert transition.mutation.result_version_id == transition.version.id
    assert transition.mutation.operation == :document_type_transition
    assert length(policy_jobs(MapSet.new([legacy.id, transition.version.id]))) == policy_count

    assert {:ok, retry_event} =
             DocumentTypeTransition.event_context(
               transition_context,
               memo.id,
               "credit_memo",
               "transition"
             )

    assert {:ok, retry} =
             DocumentTypeTransition.transition(
               context.tenant,
               memo.id,
               "credit_memo",
               transition_context,
               retry_event
             )

    assert retry.mutation.id == transition.mutation.id
    assert retry.version.id == transition.version.id

    writer_context = mutation_context(context.tenant.id, "credit-memo-after-transition")

    updated_payload = Map.put(memo_payload, "memo", "after transition")

    updated =
      process!(
        %{context | context: writer_context},
        updated_payload,
        event(writer_context, 1, "update", transition.version)
      )

    version3 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, updated.document_version_id)

    assert version3.document_type == "finance.credit_memo"
    assert version3.parent_version_id == transition.version.id

    assert immutable_version_evidence(
             TenantRecords.get!(context.tenant.id, CanonicalVersion, legacy.id)
           ) == original
  end

  test "actor update transitions a legacy head without an enclosing transaction", context do
    memo_payload = payload(context.connection.id, context.account.id)

    assert {:ok, legacy_result} =
             Reactor.run(CreditMemoReactor, %{
               tenant: context.tenant,
               payload: memo_payload
             })

    refute Repo.in_transaction?()

    key = Ecto.UUID.generate()

    assert {:ok, result} =
             CreditMemoWorkflow.process(
               context.tenant,
               Map.put(memo_payload, "memo", "transitioned outside a sandbox transaction"),
               actor: context.actor,
               actor_provenance: [
                 surface: :api,
                 action: :update,
                 target_document_id: legacy_result.document_id,
                 idempotency_scope: "credit_memo:api:command",
                 idempotency_key: key,
                 correlation_id: key,
                 executor_id: "CreditMemoProvenanceTest:legacy-update"
               ],
               quarantine?: false
             )

    assert TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id).document_type ==
             "finance.credit_memo"
  end

  test "actor create commits the Invoice refunds edge inside the authenticated root", context do
    invoice =
      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: context.tenant.id,
        source_system: "test",
        source_id: "credit-memo-source-invoice-#{System.unique_integer([:positive])}",
        document_type: "finance.invoice",
        document_number: "INV-CM-SOURCE",
        approval_status: :approved,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100"),
        balance_due: Decimal.new("100"),
        amount_paid: Decimal.new("0"),
        document_date: ~D[2026-07-26],
        effective_date: ~D[2026-07-26],
        recorded_at: @accepted_at
      })
      |> Ash.create!(tenant: context.tenant.id, authorize?: false)

    key = Ecto.UUID.generate()

    assert {:ok, result} =
             CreditMemoWorkflow.process(
               context.tenant,
               context.connection.id
               |> payload(context.account.id)
               |> Map.put("invoice_id", invoice.id),
               actor: context.actor,
               actor_provenance: [
                 surface: :api,
                 action: :create,
                 idempotency_scope: "credit_memo:api:command",
                 idempotency_key: key,
                 correlation_id: key,
                 executor_id: "CreditMemoProvenanceTest:invoice-source"
               ],
               quarantine?: false
             )

    edge =
      DocumentEdge
      |> where(
        [stored],
        stored.tenant_id == ^context.tenant.id and
          stored.source_document_id == ^result.document_id and
          stored.target_document_id == ^invoice.id and stored.edge_type == :refunds
      )
      |> then(&TenantRecords.one!(context.tenant.id, &1))

    assert edge.source_document_type == "credit_memo"
    assert edge.target_document_type == "invoice"
    assert edge.metadata["root_mutation_id"] == result.mutation_id
    assert edge.metadata["root_version_id"] == result.document_version_id
    assert is_binary(edge.metadata["source_link_digest"])
  end

  test "actor create with a missing source Invoice rolls back the entire root", context do
    source_id = "credit-memo-missing-source-#{System.unique_integer([:positive])}"
    key = Ecto.UUID.generate()

    assert_processing_error(
      CreditMemoWorkflow.process(
        context.tenant,
        context.connection.id
        |> payload(context.account.id)
        |> Map.put("source_id", source_id)
        |> Map.put("memo_id", source_id)
        |> Map.put("invoice_id", Ecto.UUID.generate()),
        actor: context.actor,
        actor_provenance: [
          surface: :api,
          action: :create,
          idempotency_scope: "credit_memo:api:command",
          idempotency_key: key,
          correlation_id: key,
          executor_id: "CreditMemoProvenanceTest:missing-invoice"
        ],
        quarantine?: false
      ),
      "credit_memo_source_invoice_missing"
    )

    assert TenantRecords.count(context.tenant.id, where(CreditMemo, source_id: ^source_id)) == 0

    assert TenantRecords.count(context.tenant.id, DocumentEdge) == 0
  end

  test "policy, journal, and tombstone reversal remain exactly once", context do
    approved_payload =
      context.connection.id
      |> payload(context.account.id)
      |> Map.put("status", "open")
      |> Map.put("approval_status", "approved")

    created = process!(context, approved_payload, event(context.context, 1, "approved"))

    version1 =
      TenantRecords.get!(context.tenant.id, CanonicalVersion, created.document_version_id)

    job1 = %Oban.Job{
      args: %{
        "tenant_id" => context.tenant.id,
        "version_id" => version1.id,
        "mutation_id" => version1.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job1)
    assert :ok = RunPoliciesWorker.perform(job1)

    assert PolicyRun
           |> where(
             [run],
             run.tenant_id == ^context.tenant.id and
               run.canonical_document_version_id == ^version1.id
           )
           |> then(&TenantRecords.count(context.tenant.id, &1)) == 1

    original =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^context.tenant.id and
          entry.canonical_document_version_id == ^version1.id
      )
      |> then(&TenantRecords.one!(context.tenant.id, &1))

    assert original.status == :posted

    voided =
      process!(
        context,
        approved_payload,
        event(context.context, 2, "void", version1),
        semantic_action: :void
      )

    version2 = TenantRecords.get!(context.tenant.id, CanonicalVersion, voided.document_version_id)

    job2 = %Oban.Job{
      args: %{
        "tenant_id" => context.tenant.id,
        "version_id" => version2.id,
        "mutation_id" => version2.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job2)
    assert :ok = RunPoliciesWorker.perform(job2)

    entries =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^context.tenant.id and
          entry.canonical_document_id == ^created.document_id
      )
      |> then(&TenantRecords.all(context.tenant.id, &1))

    assert TenantRecords.get!(context.tenant.id, JournalEntry, original.id).status == :reversed
    assert length(entries) == 2

    assert [%JournalEntry{reverses_entry_id: reversal_target, status: :posted}] =
             Enum.filter(entries, & &1.reverses_entry_id)

    assert reversal_target == original.id
  end

  test "spec, reactor, and partial trusted contexts expose one registered writer boundary",
       context do
    assert CreditMemoSpec.resource_id() == :credit_memo
    assert CreditMemoSpec.document_type() == "finance.credit_memo"
    assert CreditMemoSpec.codec() == CreditMemoCodec
    assert CreditMemoSpec.adapter() == CreditMemoAdapter
    assert CreditMemoSpec.reactor() == CreditMemoReactor
    assert CreditMemoReactor.__resource_writer_step__() == CreditMemoSpec.reactor_entrypoint()

    assert CreditMemoSpec.actor_actions() == [
             :apply,
             :bulk_void,
             :create,
             :post,
             :unapply,
             :update,
             :submit,
             :approve,
             :reject,
             :void,
             :delete,
             :update_application_balance
           ]

    canonical =
      context.connection.id
      |> payload(context.account.id)
      |> Backfill.Inbound.Payloads.CreditMemo.validate()
      |> then(fn {:ok, validated} -> Backfill.Canonical.CreditMemo.from_payload(validated) end)

    args = %{
      tenant: context.tenant,
      canonical: canonical,
      payload_map: Backfill.Canonical.CreditMemo.to_map(canonical)
    }

    assert {:error, {:persistence_failed, :mutation_context_pair_required}} =
             CreditMemoReactor.persist(args, %{mutation_context: context.context})

    assert {:error, :credit_memo_dependency_payload_missing} =
             CreditMemoAdapter.prepare_dependencies(context.tenant, [])
  end

  defp process!(context, payload, event, opts \\ []) do
    assert {:ok, result} =
             CreditMemoWorkflow.process(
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
      event_idempotency_scope: "#{context.idempotency_scope}:credit_memo",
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

  defp payload(connection_id, account_id) do
    source_id = "credit-memo-#{System.unique_integer([:positive])}"

    %{
      "memo_id" => source_id,
      "source_id" => source_id,
      "source_system" => "api",
      "connection_id" => connection_id,
      "document_number" => "CM-PROVENANCE",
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
      "document_date" => "2026-07-26",
      "effective_date" => "2026-07-26",
      "issued_at" => "2026-07-26T00:00:00Z",
      "billing_address" => %{},
      "shipping_address" => %{},
      "dimensions" => %{},
      "metadata" => %{"business_reference" => "return-1"},
      "lines" => [line("provider-line-1", account_id, "100.00")]
    }
  end

  defp line(line_ref, account_id, amount) do
    %{
      "line_key" => line_ref,
      "line_ref" => line_ref,
      "line_type" => "product",
      "description" => "Provenance Credit Memo",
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
