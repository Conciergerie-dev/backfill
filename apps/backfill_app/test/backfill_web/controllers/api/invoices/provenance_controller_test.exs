# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Invoices.ProvenanceControllerTest do
  use BackfillWeb.ConnCase, async: true
  use Oban.Testing, repo: Backfill.Repo
  @moduletag sandbox_isolation: "repeatable read"

  import Backfill.ApiClientsFixtures
  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Backfill.Canonical.Invoice, as: CanonicalInvoice
  alias Backfill.Documents.{LinesPersistence, Versioning}
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    HookExecutionEvidence
  }

  alias Backfill.Provenance.Codecs.Invoice, as: InvoiceCodec
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup,
    PolicyRun
  }

  alias Backfill.Resources.Finance.{Invoice, JournalEntry}
  alias Backfill.Workers.{AuditLogWorker, RunPoliciesWorker}

  test "REST create is actor-attributed, server-owned, reciprocal, and exactly-once", %{
    conn: conn
  } do
    client = provenance_client()
    key = "invoice-create-#{System.unique_integer([:positive])}"

    payload =
      invoice_payload("100.00")
      |> Map.merge(%{
        "status" => "approved",
        "source_system" => "forged-provider",
        "connection_id" => Ecto.UUID.generate(),
        "actor_id" => Ecto.UUID.generate(),
        "expected_base_version_id" => Ecto.UUID.generate()
      })

    first =
      conn
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> post("/v1/invoices", payload)

    response = json_response(first, 201)
    request_id = first |> get_resp_header("x-request-id") |> List.first()
    assert response["data"]["source_system"] == "api"

    assert [group] =
             scoped_all(
               from(group in LedgerMutationGroup, where: group.tenant_id == ^client.tenant.id),
               client.tenant.id
             )

    assert [mutation] =
             scoped_all(
               from(mutation in CanonicalMutation,
                 where: mutation.tenant_id == ^client.tenant.id
               ),
               client.tenant.id
             )

    assert [version] =
             scoped_all(
               from(version in CanonicalVersion, where: version.tenant_id == ^client.tenant.id),
               client.tenant.id
             )

    assert [line] =
             scoped_all(
               from(line in DocumentLine, where: line.tenant_id == ^client.tenant.id),
               client.tenant.id
             )

    invoice = scoped_get!(Invoice, response["id"], client.tenant.id)

    assert invoice.source_system == "api"
    refute invoice.connection_id == payload["connection_id"]
    assert mutation.target_locator["source_system"] == "api"
    assert mutation.target_locator["connection_id"] == invoice.connection_id
    assert line.line_key == "provider-line"

    assert group.group_kind == :api
    assert group.initiator_kind == :api_client
    assert group.initiator_id == client.id
    assert group.actor_id == nil
    assert group.executor_kind == :api
    assert group.executor_id == "BackfillWeb.Api.Invoices.Controller:create"
    assert group.correlation_id == request_id
    assert group.status == :committed

    assert mutation.mutation_group_id == group.id
    assert mutation.operation == :create
    assert mutation.expected_base_version_id == nil
    assert mutation.result_version_id == version.id
    assert version.mutation_id == mutation.id
    assert version.provenance_coverage_state == :covered

    assert Enum.count(all_enqueued(worker: RunPoliciesWorker), fn job ->
             job.args["version_id"] == version.id
           end) == 1

    assert Enum.any?(all_enqueued(worker: AuditLogWorker), fn job ->
             job.args["resource_id"] == invoice.id and
               job.args["actor_type"] == "api_client" and
               job.args["actor_id"] == client.id
           end)

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> post("/v1/invoices", payload)

    assert json_response(retry, 201) == response
    assert get_resp_header(retry, "idempotency-replayed") == ["true"]
    assert tenant_count(client.tenant.id, LedgerMutationGroup) == 1
    assert tenant_count(client.tenant.id, CanonicalMutation) == 1
    assert document_count(client.tenant.id, CanonicalVersion, invoice.id) == 1

    job = %Oban.Job{
      args: %{
        "tenant_id" => client.tenant.id,
        "version_id" => version.id,
        "mutation_id" => version.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job)
    assert :ok = RunPoliciesWorker.perform(job)

    assert PolicyRun
           |> where(
             [run],
             run.tenant_id == ^client.tenant.id and
               run.canonical_document_version_id == ^version.id
           )
           |> scoped_count(client.tenant.id) == 1

    assert JournalEntry
           |> where(
             [entry],
             entry.tenant_id == ^client.tenant.id and
               entry.canonical_document_version_id == ^version.id
           )
           |> scoped_count(client.tenant.id) == 1
  end

  test "REST update binds the exact path head across retry, no-op, conflict, and recurrence", %{
    conn: conn
  } do
    client = provenance_client()
    create_key = "invoice-recurrence-create-#{System.unique_integer([:positive])}"
    source_id = "rest-invoice-#{System.unique_integer([:positive])}"

    initial_payload =
      invoice_payload("100.00", source_id)
      |> Map.put("balance_due", "100.00")

    create_conn =
      conn
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", create_key)
      |> post("/v1/invoices", initial_payload)

    invoice_id = json_response(create_conn, 201)["id"]

    initial_version =
      scoped_one!(
        from(version in CanonicalVersion,
          where:
            version.tenant_id == ^client.tenant.id and version.document_id == ^invoice_id and
              version.latest == true
        ),
        client.tenant.id
      )

    update_key = "invoice-recurrence-b-#{System.unique_integer([:positive])}"
    update_payload = update_payload("125.00", "Invoice B")

    update_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", update_key)
      |> put("/v1/invoices/#{invoice_id}", update_payload)

    assert json_response(update_conn, 200)["data"]["total_amount"] == "125.00"

    version_b =
      scoped_one!(
        from(version in CanonicalVersion,
          where:
            version.tenant_id == ^client.tenant.id and version.document_id == ^invoice_id and
              version.latest == true
        ),
        client.tenant.id
      )

    mutation_b =
      scoped_one!(
        from(mutation in CanonicalMutation,
          where:
            mutation.tenant_id == ^client.tenant.id and
              mutation.result_version_id == ^version_b.id
        ),
        client.tenant.id
      )

    group_b = scoped_get!(LedgerMutationGroup, mutation_b.mutation_group_id, client.tenant.id)
    assert mutation_b.expected_base_version_id == initial_version.id

    assert mutation_b.expected_base_content_hash ==
             CanonicalContent.hash(
               initial_version.document_type,
               initial_version.payload
             )

    assert mutation_b.command_codec_version == 7
    assert get_in(mutation_b.command, ["hook_execution", "selection", "action_type"]) == "update"
    assert mutation_b.result_version_id == version_b.id
    assert version_b.parent_version_id == initial_version.id
    assert version_b.mutation_id == mutation_b.id

    assert Decimal.eq?(
             Decimal.new(version_b.payload["balance_due"]),
             Decimal.sub(
               Decimal.new(version_b.payload["total_amount"]),
               Decimal.new(version_b.payload["amount_paid"])
             )
           )

    assert group_b.executor_id == "BackfillWeb.Api.Invoices.Controller:update"
    assert group_b.status == :committed

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", update_key)
      |> put("/v1/invoices/#{invoice_id}", update_payload)

    assert json_response(retry, 200)["id"] == invoice_id
    assert tenant_count(client.tenant.id, CanonicalMutation) == 2
    assert document_count(client.tenant.id, CanonicalVersion, invoice_id) == 2

    conflicting =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", update_key)
      |> put("/v1/invoices/#{invoice_id}", update_payload("130.00", "Changed intent"))

    assert %{"code" => "conflict", "message" => message} = json_response(conflicting, 409)
    assert message =~ "different Invoice command"
    assert tenant_count(client.tenant.id, CanonicalMutation) == 2
    assert document_count(client.tenant.id, CanonicalVersion, invoice_id) == 2

    no_op_key = "invoice-recurrence-noop-#{System.unique_integer([:positive])}"

    no_op_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", no_op_key)
      |> put("/v1/invoices/#{invoice_id}", update_payload)

    assert json_response(no_op_conn, 200)["id"] == invoice_id

    no_op =
      scoped_one!(
        from(mutation in CanonicalMutation,
          where: mutation.tenant_id == ^client.tenant.id and mutation.outcome == :no_op
        ),
        client.tenant.id
      )

    assert no_op.expected_base_version_id == version_b.id
    assert no_op.result_version_id == nil
    assert document_count(client.tenant.id, CanonicalVersion, invoice_id) == 2

    recurrence_key = "invoice-recurrence-a-#{System.unique_integer([:positive])}"

    recurrence_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", recurrence_key)
      |> put("/v1/invoices/#{invoice_id}", update_payload("100.00", source_id))

    assert json_response(recurrence_conn, 200)["data"]["total_amount"] == "100.00"

    version_a2 =
      scoped_one!(
        from(version in CanonicalVersion,
          where:
            version.tenant_id == ^client.tenant.id and version.document_id == ^invoice_id and
              version.latest == true
        ),
        client.tenant.id
      )

    assert version_a2.id != initial_version.id
    assert version_a2.parent_version_id == version_b.id
    assert version_a2.payload == initial_version.payload
    assert version_a2.canonical_content_hash == initial_version.canonical_content_hash
    assert tenant_count(client.tenant.id, LedgerMutationGroup) == 4
    assert tenant_count(client.tenant.id, CanonicalMutation) == 4
    assert document_count(client.tenant.id, CanonicalVersion, invoice_id) == 3

    version_ids = MapSet.new([initial_version.id, version_b.id, version_a2.id])

    assert Enum.count(all_enqueued(worker: RunPoliciesWorker), fn job ->
             MapSet.member?(version_ids, job.args["version_id"])
           end) == 3
  end

  test "REST commands reject unstable lines, account aliases, and malformed identities before state",
       %{conn: conn} do
    client = provenance_client()

    unstable =
      invoice_payload("100.00")
      |> put_in(["lines"], [
        %{"line_key" => "line_1", "description" => "Ordinal only", "amount" => "100.00"}
      ])

    unstable_conn =
      conn
      |> bearer_auth(client)
      |> post("/v1/invoices", unstable)

    assert %{"code" => "conflict"} = json_response(unstable_conn, 409)
    assert tenant_count(client.tenant.id, Invoice) == 0
    assert tenant_count(client.tenant.id, LedgerMutationGroup) == 0

    account_alias =
      invoice_payload("100.00")
      |> put_in(["lines"], [
        %{
          "line_ref" => "account-alias",
          "description" => "Code is display only",
          "amount" => "100.00",
          "account_code" => "4000"
        }
      ])

    account_conn =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/invoices", account_alias)

    assert %{"code" => "conflict"} = json_response(account_conn, 409)
    assert tenant_count(client.tenant.id, Invoice) == 0
    assert tenant_count(client.tenant.id, CanonicalMutation) == 0

    malformed_create =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", "bad\tkey")
      |> post("/v1/invoices", invoice_payload("100.00"))

    assert %{"code" => "invalid_idempotency_key"} = json_response(malformed_create, 400)
    assert tenant_count(client.tenant.id, CanonicalMutation) == 0

    valid =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/invoices", invoice_payload("100.00"))

    invoice_id = json_response(valid, 201)["id"]
    request_id = valid |> get_resp_header("x-request-id") |> List.first()
    {scope, key_hash} = Digest.idempotency("invoice:api:create", "request:#{request_id}")

    assert %LedgerMutationGroup{
             idempotency_scope: ^scope,
             idempotency_key_hash: ^key_hash,
             correlation_id: ^request_id
           } =
             scoped_one!(
               from(group in LedgerMutationGroup,
                 where:
                   group.tenant_id == ^client.tenant.id and
                     group.idempotency_key_hash == ^key_hash
               ),
               client.tenant.id
             )

    mutation_count = tenant_count(client.tenant.id, CanonicalMutation)

    for {header, expected} <- [
          {"   ", "Idempotency-Key must not be blank."},
          {String.duplicate("x", 256), "Idempotency-Key must be 255 bytes or fewer."},
          {"bad\tkey", "Idempotency-Key contains invalid characters."}
        ] do
      rejected =
        build_conn()
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", header)
        |> put("/v1/invoices/#{invoice_id}", %{"memo" => "must not persist"})

      assert %{"code" => "invalid_idempotency_key", "message" => ^expected} =
               json_response(rejected, 400)
    end

    repeated =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", "first")
      |> Map.update!(:req_headers, fn headers ->
        [{"idempotency-key", "second"} | headers]
      end)
      |> put("/v1/invoices/#{invoice_id}", %{"memo" => "must not persist"})

    assert %{
             "code" => "invalid_idempotency_key",
             "message" => "Only one Idempotency-Key header is allowed."
           } = json_response(repeated, 400)

    assert tenant_count(client.tenant.id, CanonicalMutation) == mutation_count
  end

  test "REST update invokes the append-only legacy alias transition in the same group", %{
    conn: conn
  } do
    client = provenance_client()
    {invoice, legacy} = legacy_invoice!(client.tenant.id)
    original = immutable_version_evidence(legacy)
    key = "invoice-legacy-transition-#{System.unique_integer([:positive])}"
    update = update_payload("125.00", "Legacy transitioned")

    first =
      conn
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> put("/v1/invoices/#{invoice.id}", update)

    assert json_response(first, 200)["data"]["total_amount"] == "125.00"

    assert immutable_version_evidence(scoped_get!(CanonicalVersion, legacy.id, client.tenant.id)) ==
             original

    refute scoped_get!(CanonicalVersion, legacy.id, client.tenant.id).latest

    assert [transition, writer] =
             CanonicalMutation
             |> where([mutation], mutation.tenant_id == ^client.tenant.id)
             |> order_by([mutation], asc: mutation.group_ordinal)
             |> scoped_all(client.tenant.id)

    assert transition.mutation_group_id == writer.mutation_group_id
    assert transition.group_ordinal == 1
    assert transition.operation == :document_type_transition
    assert transition.expected_base_version_id == legacy.id

    transitioned = scoped_get!(CanonicalVersion, transition.result_version_id, client.tenant.id)
    updated = scoped_get!(CanonicalVersion, writer.result_version_id, client.tenant.id)
    group = scoped_get!(LedgerMutationGroup, writer.mutation_group_id, client.tenant.id)

    assert transitioned.document_type == "finance.invoice"
    assert transitioned.parent_version_id == legacy.id
    assert transitioned.payload == legacy.payload
    assert transitioned.payload_hash == legacy.payload_hash
    assert transitioned.mutation_id == transition.id

    assert writer.group_ordinal == 2
    assert writer.expected_base_version_id == transitioned.id
    assert writer.expected_base_content_hash == transitioned.canonical_content_hash
    assert updated.parent_version_id == transitioned.id
    assert updated.mutation_id == writer.id
    assert group.status == :committed

    assert Enum.count(all_enqueued(worker: RunPoliciesWorker), fn job ->
             job.args["version_id"] in [legacy.id, transitioned.id, updated.id]
           end) == 1

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> put("/v1/invoices/#{invoice.id}", update)

    assert json_response(retry, 200)["id"] == invoice.id
    assert tenant_count(client.tenant.id, LedgerMutationGroup) == 1
    assert tenant_count(client.tenant.id, CanonicalMutation) == 2
    assert document_count(client.tenant.id, CanonicalVersion, invoice.id) == 3
  end

  test "REST lifecycle routes append legal semantic occurrences with exact API identity", %{
    conn: conn
  } do
    client = provenance_client()
    invoice_id = create_api_invoice!(client, "draft")

    submitted_conn =
      conn
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-submit-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{invoice_id}/submit", %{
        "action" => "approve",
        "actor_id" => Ecto.UUID.generate(),
        "expected_base_version_id" => Ecto.UUID.generate(),
        "mutation_group_id" => Ecto.UUID.generate(),
        "event_idempotency_key" => "forged-event",
        "target_document_id" => Ecto.UUID.generate(),
        "causation_mutation_id" => Ecto.UUID.generate(),
        "root_mutation_id" => Ecto.UUID.generate()
      })

    assert json_response(submitted_conn, 200)["data"]["status"] == "pending_approval"
    submitted = assert_api_action_occurrence!(client, submitted_conn, invoice_id, :submit, :patch)

    approved_key = "invoice-approve-#{System.unique_integer([:positive])}"

    approved_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", approved_key)
      |> post("/v1/invoices/#{invoice_id}/approve")

    assert json_response(approved_conn, 200)["data"]["status"] == "approved"

    approved =
      assert_api_action_occurrence!(client, approved_conn, invoice_id, :approve, :patch)

    assert approved.expected_base_version_id == submitted.result_version_id

    mutation_count = tenant_count(client.tenant.id, CanonicalMutation)
    version_count = tenant_count(client.tenant.id, CanonicalVersion)

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", approved_key)
      |> post("/v1/invoices/#{invoice_id}/approve")

    assert json_response(retry, 200)["data"]["status"] == "approved"
    assert get_resp_header(retry, "idempotency-replayed") == ["true"]
    assert tenant_count(client.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(client.tenant.id, CanonicalVersion) == version_count

    approved_version = scoped_get!(CanonicalVersion, approved.result_version_id, client.tenant.id)

    assert Enum.count(all_enqueued(worker: RunPoliciesWorker), fn job ->
             job.args["version_id"] == approved_version.id
           end) == 1

    job = %Oban.Job{
      args: %{
        "tenant_id" => client.tenant.id,
        "version_id" => approved_version.id,
        "mutation_id" => approved_version.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job)
    assert :ok = RunPoliciesWorker.perform(job)

    assert PolicyRun
           |> where(
             [run],
             run.tenant_id == ^client.tenant.id and
               run.canonical_document_version_id == ^approved_version.id
           )
           |> scoped_count(client.tenant.id) == 1

    assert JournalEntry
           |> where(
             [entry],
             entry.tenant_id == ^client.tenant.id and
               entry.canonical_document_version_id == ^approved_version.id
           )
           |> scoped_count(client.tenant.id) == 1

    rejected_invoice_id = create_api_invoice!(client, "draft")
    submit_api_action!(client, rejected_invoice_id, :submit)

    rejected_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-reject-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{rejected_invoice_id}/reject")

    assert json_response(rejected_conn, 200)["data"]["status"] == "rejected"
    assert_api_action_occurrence!(client, rejected_conn, rejected_invoice_id, :reject, :patch)

    voided_invoice_id = create_api_invoice!(client, "approved")

    voided_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-void-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{voided_invoice_id}/void")

    assert json_response(voided_conn, 200)["data"]["status"] == "void"

    voided =
      assert_api_action_occurrence!(
        client,
        voided_conn,
        voided_invoice_id,
        :void,
        :void
      )

    assert scoped_get!(CanonicalVersion, voided.result_version_id, client.tenant.id).version_type ==
             :tombstone
  end

  test "mark-paid and confirm retain route identity and a distinct equal-state no-op", %{
    conn: conn
  } do
    client = provenance_client()
    invoice_id = create_api_invoice!(client, "draft")

    paid_conn =
      conn
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-mark-paid-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{invoice_id}/mark_paid", %{
        "semantic_action" => "void",
        "executor_id" => "forged"
      })

    assert json_response(paid_conn, 200)

    paid =
      assert_api_action_occurrence!(
        client,
        paid_conn,
        invoice_id,
        :mark_paid,
        :patch,
        route_action: :mark_paid
      )

    confirm_conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-confirm-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{invoice_id}/confirm")

    assert json_response(confirm_conn, 200)

    confirmed =
      assert_api_action_occurrence!(
        client,
        confirm_conn,
        invoice_id,
        :mark_paid,
        :patch,
        route_action: :confirm,
        outcome: :no_op
      )

    assert confirmed.expected_base_version_id == paid.result_version_id
    assert confirmed.result_version_id == nil
    assert document_count(client.tenant.id, CanonicalVersion, invoice_id) == 2
  end

  test "REST delete is retry-stable tombstone state and never physically destroys an Invoice", %{
    conn: conn
  } do
    client = provenance_client()
    invoice_id = create_api_invoice!(client, "approved")
    key = "invoice-delete-#{System.unique_integer([:positive])}"

    initial_version =
      CanonicalVersion
      |> where(
        [version],
        version.tenant_id == ^client.tenant.id and version.document_id == ^invoice_id and
          version.latest == true
      )
      |> scoped_one!(client.tenant.id)

    assert :ok =
             RunPoliciesWorker.perform(%Oban.Job{
               args: %{
                 "tenant_id" => client.tenant.id,
                 "version_id" => initial_version.id,
                 "mutation_id" => initial_version.mutation_id
               }
             })

    original_entry =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^client.tenant.id and
          entry.canonical_document_version_id == ^initial_version.id
      )
      |> scoped_one!(client.tenant.id)

    original_entry =
      if original_entry.status == :posted do
        original_entry
      else
        Ledger.post_journal_entry!(original_entry, tenant: client.tenant.id)
      end

    deleted_conn =
      conn
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> delete("/v1/invoices/#{invoice_id}")

    assert %{"deleted" => true, "tombstoned" => true} = json_response(deleted_conn, 200)

    deleted =
      assert_api_action_occurrence!(client, deleted_conn, invoice_id, :delete, :tombstone)

    assert scoped_get!(Invoice, invoice_id, client.tenant.id).approval_status == :void
    tombstone = scoped_get!(CanonicalVersion, deleted.result_version_id, client.tenant.id)
    assert tombstone.version_type == :tombstone

    assert Enum.count(all_enqueued(worker: RunPoliciesWorker), fn job ->
             job.args["version_id"] == tombstone.id
           end) == 1

    tombstone_job = %Oban.Job{
      args: %{
        "tenant_id" => client.tenant.id,
        "version_id" => tombstone.id,
        "mutation_id" => tombstone.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(tombstone_job)
    assert :ok = RunPoliciesWorker.perform(tombstone_job)

    assert scoped_get!(JournalEntry, original_entry.id, client.tenant.id).status == :reversed

    assert JournalEntry
           |> where(
             [entry],
             entry.tenant_id == ^client.tenant.id and
               entry.reverses_entry_id == ^original_entry.id
           )
           |> scoped_count(client.tenant.id) == 1

    mutation_count = tenant_count(client.tenant.id, CanonicalMutation)
    version_count = tenant_count(client.tenant.id, CanonicalVersion)

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> delete("/v1/invoices/#{invoice_id}")

    assert json_response(retry, 200)["tombstoned"] == true
    assert tenant_count(client.tenant.id, CanonicalMutation) == mutation_count
    assert tenant_count(client.tenant.id, CanonicalVersion) == version_count
    assert scoped_get!(Invoice, invoice_id, client.tenant.id)

    other_invoice_id = create_api_invoice!(client, "draft")

    changed_target =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> delete("/v1/invoices/#{other_invoice_id}")

    assert %{"code" => "conflict"} = json_response(changed_target, 409)
    assert scoped_get!(Invoice, other_invoice_id, client.tenant.id).approval_status == :draft
  end

  test "lifecycle commands fail closed for illegal state, malformed identity, and other tenants",
       %{
         conn: conn
       } do
    owner = provenance_client()
    attacker = provenance_client()
    invoice_id = create_api_invoice!(owner, "approved")
    mutation_count = tenant_count(owner.tenant.id, CanonicalMutation)

    illegal =
      conn
      |> bearer_auth(owner)
      |> post("/v1/invoices/#{invoice_id}/submit")

    assert %{"code" => "conflict"} = json_response(illegal, 409)

    malformed =
      build_conn()
      |> bearer_auth(owner)
      |> put_req_header("idempotency-key", "bad\tkey")
      |> post("/v1/invoices/#{invoice_id}/void")

    assert %{"code" => "invalid_idempotency_key"} = json_response(malformed, 400)

    hidden =
      build_conn()
      |> bearer_auth(attacker)
      |> delete("/v1/invoices/#{invoice_id}")

    assert %{"code" => "not_found"} = json_response(hidden, 404)
    assert tenant_count(owner.tenant.id, CanonicalMutation) == mutation_count
    assert scoped_get!(Invoice, invoice_id, owner.tenant.id).approval_status == :approved
  end

  test "lifecycle commands reject missing, mismatched, and corrupted canonical heads", %{
    conn: conn
  } do
    client = provenance_client()

    versionless =
      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: client.tenant.id,
        source_system: "api",
        source_id: "versionless-#{System.unique_integer([:positive])}",
        document_type: "finance.invoice",
        approval_status: :draft,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        document_date: ~D[2026-07-23],
        effective_date: ~D[2026-07-23],
        recorded_at: ~U[2026-07-23 12:00:00Z]
      })
      |> Ash.create!(tenant: client.tenant.id, authorize?: false)

    missing =
      conn
      |> bearer_auth(client)
      |> post("/v1/invoices/#{versionless.id}/submit")

    assert %{"code" => "conflict"} = json_response(missing, 409)

    locator_invoice_id = create_api_invoice!(client, "draft")
    corrupted_invoice_id = create_api_invoice!(client, "draft")

    Repo.with_tenant(client.tenant.id, fn ->
      Invoice
      |> where(
        [invoice],
        invoice.tenant_id == ^client.tenant.id and invoice.id == ^locator_invoice_id
      )
      |> Repo.update_all(set: [source_id: "mismatched-source"])

      corrupted_head =
        CanonicalVersion
        |> where(
          [version],
          version.tenant_id == ^client.tenant.id and
            version.document_id == ^corrupted_invoice_id and version.latest == true
        )
        |> scoped_one!(client.tenant.id)

      corrupted_head
      |> Ecto.Changeset.change(latest: false)
      |> Repo.update!()

      corrupted_attrs =
        corrupted_head
        |> Map.take(CanonicalVersion.__schema__(:fields))
        |> Map.merge(%{
          id: Ecto.UUID.generate(),
          parent_version_id: corrupted_head.id,
          version_sequence: corrupted_head.version_sequence + 1,
          canonical_content_hash: String.duplicate("f", 64),
          mutation_id: nil,
          provenance_coverage_state: :legacy_unattributed,
          latest: true,
          inserted_at: DateTime.utc_now(),
          updated_at: DateTime.utc_now()
        })

      %CanonicalVersion{}
      |> Ecto.Changeset.change(corrupted_attrs)
      |> Repo.insert!()
    end)

    mutation_count = tenant_count(client.tenant.id, CanonicalMutation)

    mismatched =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/invoices/#{locator_invoice_id}/submit")

    assert %{"code" => "conflict"} = json_response(mismatched, 409)

    corrupted =
      build_conn()
      |> bearer_auth(client)
      |> delete("/v1/invoices/#{corrupted_invoice_id}")

    assert %{"code" => "conflict"} = json_response(corrupted, 409)
    assert tenant_count(client.tenant.id, CanonicalMutation) == mutation_count
    assert scoped_get!(Invoice, locator_invoice_id, client.tenant.id).approval_status == :draft
    assert scoped_get!(Invoice, corrupted_invoice_id, client.tenant.id).approval_status == :draft
  end

  test "REST lifecycle invokes the append-only legacy transition before the semantic event", %{
    conn: conn
  } do
    client = provenance_client()
    {invoice, legacy} = legacy_invoice!(client.tenant.id)
    key = "invoice-lifecycle-transition-#{System.unique_integer([:positive])}"

    submitted_conn =
      conn
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> post("/v1/invoices/#{invoice.id}/submit")

    assert json_response(submitted_conn, 200)["data"]["status"] == "pending_approval"

    assert [transition, submitted] =
             CanonicalMutation
             |> where([mutation], mutation.tenant_id == ^client.tenant.id)
             |> order_by([mutation], asc: mutation.group_ordinal)
             |> scoped_all(client.tenant.id)

    transitioned = scoped_get!(CanonicalVersion, transition.result_version_id, client.tenant.id)

    submitted_version =
      scoped_get!(CanonicalVersion, submitted.result_version_id, client.tenant.id)

    assert transition.operation == :document_type_transition
    assert transition.expected_base_version_id == legacy.id
    assert submitted.operation == :patch
    assert submitted.command["semantic_action"] == "submit"
    assert submitted.expected_base_version_id == transitioned.id
    assert submitted_version.parent_version_id == transitioned.id
    assert transition.mutation_group_id == submitted.mutation_group_id

    retry =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header("idempotency-key", key)
      |> post("/v1/invoices/#{invoice.id}/submit")

    assert json_response(retry, 200)["data"]["status"] == "pending_approval"
    assert tenant_count(client.tenant.id, CanonicalMutation) == 2
    assert document_count(client.tenant.id, CanonicalVersion, invoice.id) == 3
  end

  defp create_api_invoice!(client, status) do
    conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-lifecycle-create-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices", Map.put(invoice_payload("100.00"), "status", status))

    json_response(conn, 201)["id"]
  end

  defp submit_api_action!(client, invoice_id, action) do
    conn =
      build_conn()
      |> bearer_auth(client)
      |> put_req_header(
        "idempotency-key",
        "invoice-lifecycle-#{action}-#{System.unique_integer([:positive])}"
      )
      |> post("/v1/invoices/#{invoice_id}/#{action}")

    assert json_response(conn, 200)
    conn
  end

  defp assert_api_action_occurrence!(
         client,
         conn,
         invoice_id,
         semantic_action,
         operation,
         opts \\ []
       ) do
    route_action = Keyword.get(opts, :route_action, semantic_action)
    outcome = Keyword.get(opts, :outcome, :version_created)

    group =
      scoped_one!(
        from(group in LedgerMutationGroup,
          where:
            group.tenant_id == ^client.tenant.id and
              group.executor_id ==
                ^"BackfillWeb.Api.Invoices.Controller:#{route_action}"
        ),
        client.tenant.id
      )

    mutation =
      scoped_one!(
        from(mutation in CanonicalMutation,
          where:
            mutation.tenant_id == ^client.tenant.id and
              mutation.document_id == ^invoice_id and
              mutation.mutation_group_id == ^group.id
        ),
        client.tenant.id
      )

    parent = scoped_get!(CanonicalVersion, mutation.expected_base_version_id, client.tenant.id)
    request_id = conn |> get_resp_header("x-request-id") |> List.first()

    assert mutation.operation == operation
    assert mutation.outcome == outcome
    assert mutation.command_codec_version == if(semantic_action == :delete, do: 6, else: 5)
    assert mutation.command["semantic_action"] == Atom.to_string(semantic_action)
    assert mutation.expected_base_content_hash == InvoiceCodec.content_hash(parent)
    assert mutation.causation_mutation_id == nil
    assert mutation.root_mutation_id == nil

    assert mutation.target_locator == %{
             "connection_id" => parent.payload["connection_id"],
             "source_id" => parent.payload["source_id"],
             "source_system" => parent.payload["source_system"]
           }

    evidence = mutation.command["hook_execution"]
    assert mutation.read_set["hook_execution"] == evidence
    assert HookExecutionEvidence.valid_evidence?(evidence)
    assert get_in(evidence, ["selection", "action_type"]) == "update"
    assert get_in(evidence, ["selection", "execution_surface"]) == "not_hook_capable"
    assert evidence["executions"] == []

    case outcome do
      :version_created ->
        version = scoped_get!(CanonicalVersion, mutation.result_version_id, client.tenant.id)
        assert version.parent_version_id == parent.id
        assert version.mutation_id == mutation.id
        assert version.provenance_coverage_state == :covered

      :no_op ->
        assert mutation.result_version_id == nil
        assert mutation.result_content_hash == nil
    end

    assert group.group_kind == :api
    assert group.initiator_kind == :api_client
    assert group.initiator_id == client.id
    assert group.actor_id == nil
    assert group.executor_kind == :api
    assert group.correlation_id == request_id
    assert group.status == :committed
    mutation
  end

  defp provenance_client do
    tenant = tenant_fixture(%{with_default_chart: true})
    api_client_fixture(%{tenant: tenant})
  end

  defp invoice_payload(total_amount, source_id \\ nil) do
    source_id = source_id || "rest-invoice-#{System.unique_integer([:positive])}"

    %{
      "invoice_id" => source_id,
      "currency" => "USD",
      "total_amount" => total_amount,
      "document_date" => "2026-07-23",
      "issued_at" => "2026-07-23T12:00:00Z",
      "document_number" => source_id,
      "lines" => [
        %{
          "line_key" => "line_1",
          "line_ref" => "provider-line",
          "description" => "Provenance REST Invoice",
          "amount" => total_amount
        }
      ]
    }
  end

  defp update_payload(total_amount, document_number) do
    %{
      "total_amount" => total_amount,
      "document_number" => document_number,
      "lines" => [
        %{
          "line_ref" => "provider-line",
          "description" => "Provenance REST Invoice",
          "amount" => total_amount
        }
      ]
    }
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end

  defp tenant_count(tenant_id, resource) do
    resource
    |> where([record], record.tenant_id == ^tenant_id)
    |> scoped_count(tenant_id)
  end

  defp document_count(tenant_id, resource, document_id) do
    resource
    |> where(
      [record],
      record.tenant_id == ^tenant_id and record.document_id == ^document_id
    )
    |> scoped_count(tenant_id)
  end

  defp scoped_all(query, tenant_id),
    do: Repo.with_tenant(tenant_id, fn -> Repo.all(query) end)

  defp scoped_one!(query, tenant_id),
    do: Repo.with_tenant(tenant_id, fn -> Repo.one!(query) end)

  defp scoped_get!(resource, id, tenant_id),
    do: Repo.with_tenant(tenant_id, fn -> Repo.get!(resource, id) end)

  defp scoped_count(query, tenant_id),
    do: Repo.with_tenant(tenant_id, fn -> Repo.aggregate(query, :count, :id) end)

  defp legacy_invoice!(tenant_id) do
    source_id = "legacy-rest-invoice-#{System.unique_integer([:positive])}"

    {:ok, validated} =
      "100.00"
      |> invoice_payload(source_id)
      |> Map.merge(%{"source_system" => "api", "status" => "draft"})
      |> InvoicePayload.validate()

    payload = validated |> CanonicalInvoice.from_payload() |> CanonicalInvoice.to_map()

    invoice =
      Invoice
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: tenant_id,
        source_system: "api",
        source_id: source_id,
        document_type: "finance.invoice",
        document_number: source_id,
        approval_status: :draft,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        document_date: ~D[2026-07-23],
        effective_date: ~D[2026-07-23],
        recorded_at: ~U[2026-07-23 12:00:00Z]
      })
      |> Ash.create!(tenant: tenant_id, authorize?: false)

    {:ok, legacy} =
      Versioning.create_version(invoice, "invoice", tenant_id, payload_map: payload)

    {:ok, _lines} =
      LinesPersistence.persist_lines(
        tenant_id,
        invoice.id,
        legacy.id,
        payload["lines"],
        authorize?: false
      )

    {invoice, legacy}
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
      :provenance_coverage_state,
      :coverage_epoch_id,
      :inserted_at
    ])
  end
end
