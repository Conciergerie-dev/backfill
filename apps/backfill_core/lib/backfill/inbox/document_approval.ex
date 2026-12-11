# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApproval do
  @moduledoc """
  Authenticates and commits one extracted Invoice, Expense, Vendor Bill or Quote review.

  Approval runs under one tenant transaction. It locks and re-authenticates the
  inbox task, upload, current blob, extraction envelope, actor membership, UUID
  references, and empty create target before invoking the registered canonical
  workflow. The verified source file is then attached to the created record, and
  the task is resolved only after the canonical root and attachment succeed.
  """

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.Actor
  alias Backfill.ApiClients.ApiClient
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Domains.{Document, Finance, Inbox, Ledger}
  alias Backfill.Inbox.DocumentApproval.{Evidence, ExtractedBill}
  alias Backfill.Permissions

  alias Backfill.Inbound.Finance.{
    ExpenseReactor,
    ExpenseWorkflow,
    InvoiceReactor,
    InvoiceWorkflow,
    QuoteWorkflow,
    VendorBillWorkflow
  }

  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Provenance.Codecs.Expense, as: ExpenseCodec
  alias Backfill.Provenance.Codecs.Invoice, as: InvoiceCodec
  alias Backfill.Repo
  alias Backfill.Resources.{Attachment, CanonicalMutation, CanonicalVersion}
  alias Backfill.Resources.Finance.{Account, Customer, Vendor}
  alias Backfill.Resources.Finance.{Expense, Invoice, Quote, VendorBill}
  alias Backfill.Resources.Inbox.Task
  alias Backfill.Resources.{Tenant, TenantUser}
  alias Backfill.Resources.Upload
  alias Backfill.Storage
  alias Backfill.TenantContext
  alias Backfill.Uploads

  @schema_version Evidence.schema_version()
  @completion_key "document_approval_completion"
  @kinds [:invoice, :expense]
  # Fork: created through their UI workflows, without signed document-review evidence.
  @direct_kinds [:vendor_bill, :quote]

  @type request_identity :: %{
          required(:request_id) => String.t(),
          required(:session_digest) => String.t()
        }

  @doc "Approves one exact open document-review task through its registered workflow."
  @spec approve(map(), Ecto.UUID.t(), atom(), map(), Actor.t(), request_identity()) ::
          {:ok, map()} | {:error, term()}
  def approve(tenant, task_id, kind, reviewed_payload, actor, request_identity)
      when kind in @kinds and is_binary(task_id) and is_map(reviewed_payload) and
             is_map(request_identity) do
    tenant_id = tenant.id

    with :ok <- validate_actor(actor, tenant_id),
         :ok <- validate_request_identity(request_identity) do
      approval_transaction(
        tenant,
        task_id,
        kind,
        reviewed_payload,
        actor,
        request_identity
      )
    end
  end

  def approve(tenant, task_id, kind, reviewed_payload, actor, request_identity)
      when kind in @direct_kinds and is_binary(task_id) and is_map(reviewed_payload) and
             is_map(request_identity) do
    with :ok <- validate_actor(actor, tenant.id),
         :ok <- validate_request_identity(request_identity) do
      TenantContext.with(tenant.id, fn ->
        run_direct_transaction(tenant, task_id, kind, reviewed_payload, actor)
      end)
    end
  end

  def approve(_tenant, _task_id, _kind, _reviewed_payload, _actor, _request_identity),
    do: {:error, :document_approval_request_invalid}

  @doc """
  Fork: approves an extracted purchase invoice or receipt as a draft vendor bill on behalf of
  an API key, as extracted, or attaches it to the bill of the same purchase.

  The key must belong to the tenant and carry `documents:write`. A retry by the same key
  returns the same record.
  """
  @spec approve_extracted(map(), Ecto.UUID.t(), Actor.t(), request_identity()) ::
          {:ok, %{document_id: Ecto.UUID.t(), merged: boolean()}} | {:error, term()}
  def approve_extracted(tenant, task_id, %Actor{} = actor, request_identity)
      when is_binary(task_id) and is_map(request_identity) do
    with :ok <- validate_api_actor(actor, tenant.id),
         :ok <- validate_request_identity(request_identity) do
      TenantContext.with(tenant.id, fn ->
        run_extracted_transaction(tenant.id, task_id, actor, request_identity)
      end)
    end
  end

  def approve_extracted(_tenant, _task_id, _actor, _request_identity),
    do: {:error, :document_approval_actor_unauthorized}

  defdelegate valid_source_evidence?(evidence), to: Evidence

  defdelegate valid_command_source_evidence?(evidence, kind, input, effective, locator),
    to: Evidence

  @doc "Validates evidence against the authenticated host values used to invoke the workflow."
  @spec valid_approval_binding?(map(), map()) :: boolean()
  def valid_approval_binding?(
        evidence,
        %{
          tenant_id: tenant_id,
          kind: kind,
          payload: payload,
          actor: %Actor{} = actor,
          request_identity: request_identity,
          authority: authority
        }
      )
      when kind in @kinds and is_map(payload) and is_map(request_identity) and is_map(authority) do
    kind_name = Atom.to_string(kind)
    target_locator = target_locator(payload)

    with true <-
           valid_command_source_evidence?(
             evidence,
             kind_name,
             payload,
             payload,
             target_locator
           ),
         %{"state" => state} <- evidence,
         true <- state["tenant_id"] == tenant_id,
         true <- state["task_authority_digest"] == authority["authority_digest"],
         true <- state["file"] == authority["file"],
         true <- state["extraction"] == authority["extraction"],
         true <- state["source"] == source_binding(authority),
         true <-
           state["actor"] ==
             actor_binding(actor, request_identity) do
      true
    else
      _mismatch -> false
    end
  end

  def valid_approval_binding?(_evidence, _binding), do: false

  @doc "Validates document-review evidence against the trusted shared-writer claim."
  @spec valid_writer_binding?(map(), map()) :: boolean()
  def valid_writer_binding?(
        %{"state" => state, "digest" => evidence_digest} = evidence,
        binding
      )
      when is_map(state) and is_map(binding) do
    kind = state["document_kind"]
    command_key_digest = state["command_key_digest"]

    Enum.all?([
      valid_source_evidence?(evidence),
      kind in ["invoice", "expense"],
      state["tenant_id"] == binding.tenant_id,
      binding.group_kind == :ui,
      state["actor"]["tenant_id"] == binding.actor_tenant_id,
      state["actor"]["user_id"] == binding.actor_id,
      state["actor"]["tenant_user_id"] == binding.actor_tenant_user_id,
      state["actor"]["membership_role"] == Atom.to_string(binding.actor_role),
      state["actor"]["membership_status"] == Atom.to_string(binding.actor_membership_status),
      binding.idempotency_scope == "document-review:#{kind}:create",
      binding.idempotency_key_digest == command_key_digest,
      binding.correlation_id == evidence_digest,
      binding.executor_kind == :ui,
      binding.executor_id == "Backfill.Inbox.DocumentApproval/#{kind}/create",
      binding.document_type == "finance.#{kind}",
      binding.event_scope == "document-review:#{kind}:create:#{kind}",
      CanonicalJSON.sha256(%{"command_key" => binding.event_key}) == command_key_digest,
      binding.group_ordinal == 1,
      is_nil(binding.expected_base_version_id),
      is_nil(binding.expected_base_content_hash),
      binding.command_action == :create,
      is_nil(binding.semantic_action),
      is_map(binding.source_evidence_input),
      CanonicalJSON.sha256(binding.source_evidence_input) == state["reviewed_payload_digest"],
      binding.source_evidence_request_identity == %{
        request_id: state["actor"]["request_id"],
        session_digest: state["actor"]["session_digest"]
      },
      state["command"]["target_locator"] == binding.target_locator
    ])
  end

  def valid_writer_binding?(_evidence, _binding), do: false

  defp approve_locked(tenant, task_id, kind, reviewed_payload, actor, request_identity) do
    with {:ok, tenant, actor} <-
           reconstruct_actor(tenant.id, Actor.user_id(actor), Actor.tenant_user_id(actor)),
         %Task{} = task <- lock_task(tenant.id, task_id),
         %Upload{} = upload <- lock_upload(tenant.id, task.source_id),
         {:ok, verified} <- DocumentExtractionEvidence.verify(task, upload),
         :ok <- verify_document_kind(kind, verified.result),
         {:ok, blob} <- verify_blob(upload),
         :ok <- verify_task_state(task, kind, actor),
         prepared <- prepare_payload(reviewed_payload, tenant, task, kind),
         {:ok, workflow_payload, reads} <- authorize_payload(tenant.id, kind, prepared),
         {:ok, reactor_payload} <- canonical_approval_payload(kind, workflow_payload),
         payload <- canonical_command_payload(kind, reactor_payload),
         command_key <- command_key(task, kind, verified.authority),
         :ok <- verify_target(tenant.id, task, kind, payload, command_key),
         {:ok, source_evidence} <-
           build_source_evidence(%{
             tenant: tenant,
             task: task,
             upload: upload,
             kind: kind,
             payload: payload,
             reads: reads,
             actor: actor,
             request_identity: request_identity,
             authority: verified.authority,
             command_key: command_key
           }),
         {:ok, result} <-
           run_workflow(
             tenant,
             kind,
             workflow_payload,
             payload,
             actor,
             request_identity,
             source_evidence,
             command_key
           ),
         :ok <- attach_source_file(tenant.id, kind, upload, blob, result, actor),
         {:ok, _task} <- resolve_task(task, kind, result, actor, tenant.id, command_key) do
      {:ok, result}
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp run_direct_transaction(tenant, task_id, kind, reviewed_payload, actor) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      finish_approval(approve_direct_locked(tenant, task_id, kind, reviewed_payload, actor))
    end)
    |> Repo.unwrap_transaction()
  end

  defp approve_direct_locked(tenant, task_id, kind, reviewed_payload, actor) do
    with {:ok, tenant, actor} <-
           reconstruct_actor(tenant.id, Actor.user_id(actor), Actor.tenant_user_id(actor)),
         %Task{} = task <- lock_task(tenant.id, task_id),
         %Upload{} = upload <- lock_upload(tenant.id, task.source_id),
         {:ok, verified} <- DocumentExtractionEvidence.verify(task, upload),
         :ok <- verify_document_kind(kind, verified.result),
         {:ok, blob} <- verify_blob(upload),
         :ok <- verify_task_state(task, kind, actor),
         command_key = command_key(task, kind, verified.authority),
         proof = direct_proof(kind, verified.result),
         payload =
           reviewed_payload
           |> prepare_direct_payload(tenant, task, kind)
           |> put_proof(proof),
         {:ok, result} <- direct_target(tenant, task, kind, payload, actor, command_key),
         :ok <- attach_source_file(tenant.id, kind, upload, blob, result, actor),
         {:ok, _task} <-
           resolve_direct_task(task, kind, result, actor, tenant.id, command_key, proof: proof) do
      {:ok, result}
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp run_extracted_transaction(tenant_id, task_id, actor, request_identity) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)
      finish_approval(approve_extracted_locked(tenant_id, task_id, actor, request_identity))
    end)
    |> Repo.unwrap_transaction()
  end

  defp approve_extracted_locked(tenant_id, task_id, actor, request_identity) do
    with {:ok, tenant, actor} <- reconstruct_api_actor(tenant_id, actor),
         %Task{} = task <- lock_task(tenant_id, task_id),
         %Upload{} = upload <- lock_upload(tenant_id, task.source_id) do
      case api_completion(task, actor) do
        {:ok, result} -> {:ok, result}
        :none -> approve_extracted_task(tenant, task, upload, actor, request_identity)
      end
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp approve_extracted_task(tenant, task, upload, actor, request_identity) do
    with :ok <- api_task_open(task),
         {:ok, verified} <- DocumentExtractionEvidence.verify(task, upload),
         {:ok, proof} <- ExtractedBill.proof(verified.result, tenant),
         {:ok, blob} <- verify_blob(upload),
         command_key = command_key(task, :vendor_bill, verified.authority),
         payload =
           verified.result
           |> ExtractedBill.payload(proof, tenant)
           |> then(&prepare_direct_payload(&1, tenant, task, :vendor_bill)),
         {:ok, vendor, _read} <-
           authorize_party(tenant.id, Vendor, nil, payload["vendor_name"]),
         provenance = api_provenance(request_identity),
         {:ok, outcome} <-
           api_bill(tenant, task, payload, vendor, proof, actor, command_key, provenance),
         result = %{document_id: outcome.document_id},
         :ok <- attach_source_file(tenant.id, :vendor_bill, upload, blob, result, actor),
         {:ok, _task} <-
           resolve_direct_task(task, :vendor_bill, result, actor, tenant.id, command_key,
             proof: proof,
             metadata: %{"api_approval" => api_approval(actor, request_identity, proof, outcome)},
             notes_suffix: ":api-client:#{actor.api_client_id}"
           ) do
      {:ok, %{document_id: outcome.document_id, merged: outcome.merged}}
    end
  end

  # Before creating anything, a receipt or invoice of an already recorded purchase joins its bill.
  defp api_bill(tenant, task, payload, vendor, proof, actor, command_key, provenance) do
    case {ExtractedBill.matches(tenant.id, vendor, payload), proof} do
      {[], _proof} ->
        create_api_bill(tenant, task, payload, vendor, actor, command_key, provenance)

      {[bill], "receipt"} ->
        {:ok, %{document_id: bill.id, merged: true}}

      {[bill], "invoice"} ->
        if ExtractedBill.bill_proof(bill) == "receipt",
          do: upgrade_proof(tenant, bill, actor, command_key, provenance),
          else: {:error, :probable_duplicate}

      _ambiguous ->
        {:error, :probable_duplicate}
    end
  end

  defp create_api_bill(tenant, task, payload, vendor, actor, command_key, provenance) do
    with {:ok, account_id} <- ExtractedBill.expense_account(tenant.id, vendor),
         payload =
           payload
           |> Map.update!("lines", &put_charge_account(&1, account_id))
           |> put_metadata("vat_allocation", ExtractedBill.vat_allocation(tenant.id, vendor)),
         {:ok, %{document_id: document_id}} <-
           create_direct(tenant, task, :vendor_bill, payload, actor, command_key, provenance) do
      {:ok, %{document_id: document_id, merged: false}}
    end
  end

  # The invoice replaces the receipt as the bill's proof: a new canonical version records it.
  defp upgrade_proof(tenant, bill, actor, command_key, provenance) do
    with %CanonicalVersion{payload: current} <- lock_target_head(tenant.id, bill.id),
         payload =
           current
           |> Map.update(
             "metadata",
             %{"proof" => "invoice"},
             &Map.put(&1 || %{}, "proof", "invoice")
           )
           |> Map.put("bill_id", bill.source_id)
           |> Map.put("source_id", bill.source_id)
           |> Map.put("source_system", bill.source_system)
           |> Map.put("connection_id", bill.connection_id),
         {:ok, _result} <-
           VendorBillWorkflow.process(tenant, payload,
             actor: actor,
             actor_provenance:
               Keyword.merge(provenance,
                 action: :update,
                 target_document_id: bill.id,
                 idempotency_scope: "document-review:vendor_bill:proof",
                 idempotency_key: command_key,
                 executor_id: "Backfill.Inbox.DocumentApproval/vendor_bill/proof"
               ),
             quarantine?: false,
             reactor_async?: false,
             workflow_tracking?: false
           ) do
      {:ok, %{document_id: bill.id, merged: true}}
    else
      nil -> {:error, :document_approval_target_changed}
      {:error, _reason} = error -> error
    end
  end

  defp api_provenance(request_identity),
    do: [surface: :api, correlation_id: request_identity.request_id]

  defp api_approval(actor, request_identity, proof, outcome) do
    %{
      "api_client_id" => actor.api_client_id,
      "api_client_name" => actor.api_client_name,
      "request_id" => request_identity.request_id,
      "proof" => proof,
      "merged" => outcome.merged
    }
  end

  # Snoozed still waits for review, as `Backfill.Documents.Status` reports it.
  defp api_task_open(%Task{status: status}) when status in [:open, :in_progress, :snoozed],
    do: :ok

  defp api_task_open(_task), do: {:error, :document_not_awaiting_review}

  defp api_completion(%Task{status: :resolved, metadata: metadata} = task, actor) do
    approval = Map.get(metadata || %{}, "api_approval") || %{}
    completion = get_in(metadata || %{}, [@completion_key, "state"]) || %{}

    if approval["api_client_id"] == actor.api_client_id and
         completion["document_kind"] == "vendor_bill" and
         completed_record?(task.tenant_id, :vendor_bill, completion["document_id"]),
       do: {:ok, %{document_id: completion["document_id"], merged: approval["merged"] == true}},
       else: :none
  end

  defp api_completion(_task, _actor), do: :none

  defp validate_api_actor(%Actor{user: nil} = actor, tenant_id) do
    if is_binary(actor.api_client_id) and Actor.tenant_id(actor) == tenant_id,
      do: :ok,
      else: {:error, :document_approval_actor_unauthorized}
  end

  defp validate_api_actor(_actor, _tenant_id), do: {:error, :document_approval_actor_unauthorized}

  # documents:write is the authority to approve; the records it reads and writes need finance:*.
  defp reconstruct_api_actor(tenant_id, actor) do
    now = DateTime.utc_now()

    with %ApiClient{} = client <-
           ApiClient
           |> where(
             [row],
             row.tenant_id == ^tenant_id and row.id == ^actor.api_client_id and
               is_nil(row.revoked_at) and (is_nil(row.expires_at) or row.expires_at > ^now)
           )
           |> lock("FOR SHARE")
           |> Repo.one(),
         true <- Permissions.permission_matches?(client.scopes || [], "documents:write"),
         %Tenant{} = tenant <-
           Tenant
           |> where([row], row.id == ^tenant_id)
           |> lock("FOR SHARE")
           |> Repo.one() do
      {:ok, tenant,
       Actor.for_api_client(tenant,
         scopes: Enum.uniq((client.scopes || []) ++ ["finance:read", "finance:write"]),
         api_client_id: client.id,
         api_client_name: client.name
       )}
    else
      _unauthorized -> {:error, :document_approval_actor_unauthorized}
    end
  end

  # What the source document proves: a receipt is a paid supplier invoice still lacking the invoice.
  defp direct_proof(:vendor_bill, %{"document_type" => "receipt"}), do: "receipt"
  defp direct_proof(:vendor_bill, _extracted), do: "invoice"
  defp direct_proof(_kind, _extracted), do: nil

  defp put_proof(payload, nil), do: payload

  defp put_proof(payload, proof),
    do: Map.update(payload, "metadata", %{"proof" => proof}, &Map.put(&1 || %{}, "proof", proof))

  defp prepare_direct_payload(payload, tenant, task, kind) do
    payload
    |> Map.put("source_system", "ui")
    |> Map.put("source_id", "document-review:#{task.id}:#{kind}")
    |> ConnectionDefaults.put_api_connection_id(tenant)
  end

  # The UI surface rewrites source_id, so a retry finds its record through the completion state.
  defp direct_target(tenant, task, kind, payload, actor, command_key) do
    completion = get_in(task.metadata || %{}, [@completion_key, "state"]) || %{}

    cond do
      task.status in [:open, :in_progress] ->
        create_direct(tenant, task, kind, payload, actor, command_key)

      completion["document_kind"] == Atom.to_string(kind) and
          completed_record?(tenant.id, kind, completion["document_id"]) ->
        {:ok, %{document_id: completion["document_id"]}}

      true ->
        {:error, :document_approval_target_changed}
    end
  end

  defp completed_record?(tenant_id, kind, document_id) when is_binary(document_id) do
    resource = if kind == :vendor_bill, do: VendorBill, else: Quote

    resource
    |> where([row], row.tenant_id == ^tenant_id and row.id == ^document_id)
    |> lock("FOR SHARE")
    |> Repo.exists?()
  end

  defp completed_record?(_tenant_id, _kind, _document_id), do: false

  defp create_direct(tenant, task, kind, payload, actor, command_key),
    do: create_direct(tenant, task, kind, payload, actor, command_key, [])

  defp create_direct(tenant, task, :vendor_bill, payload, actor, command_key, provenance) do
    lines = Map.get(payload, "lines", [])

    with true <- valid_lines?(lines) || {:error, :document_approval_vendor_bill_lines_required},
         {:ok, _accounts} <-
           authorize_accounts(
             tenant.id,
             lines |> Enum.reject(&tax_line?/1) |> Enum.map(& &1["account_id"])
           ),
         {:ok, vendor} <-
           ensure_party(tenant, task, Vendor, payload["vendor_id"], payload["vendor_name"], actor) do
      bill_date = presence(payload["bill_date"])

      workflow_payload =
        payload
        |> Map.take(
          ~w(source_system source_id connection_id document_number currency total_amount metadata)
        )
        |> Map.merge(%{
          "bill_id" => payload["source_id"],
          "vendor_id" => vendor.id,
          "document_date" => bill_date,
          "effective_date" => bill_date,
          "bill_date" => bill_date,
          "due_date" => presence(payload["due_date"]) || bill_date,
          # Without VAT lines, the subtotal is the total.
          "subtotal" => presence(payload["subtotal"]) || payload["total_amount"],
          "tax_amount" => presence(payload["tax_amount"]),
          # Posting stays the bill's own lifecycle step (journal entries, approval settings).
          "status" => "draft",
          "approval_status" => "draft",
          "lines" => Enum.map(lines, &direct_line(&1, ["account_id"]))
        })

      VendorBillWorkflow.process(
        tenant,
        workflow_payload,
        direct_opts(:vendor_bill, actor, command_key, provenance)
      )
    end
  end

  defp create_direct(tenant, task, :quote, payload, actor, command_key, _provenance) do
    lines = Map.get(payload, "lines", [])

    with true <- valid_lines?(lines) || {:error, :document_approval_quote_lines_required},
         {:ok, customer} <-
           ensure_party(
             tenant,
             task,
             Customer,
             payload["customer_id"],
             payload["customer_name"],
             actor
           ) do
      workflow_payload =
        payload
        |> Map.take(
          ~w(source_system source_id connection_id document_number currency total_amount issued_at expires_at)
        )
        |> Map.merge(%{
          "issued_at" => datetime(payload["issued_at"]),
          "expires_at" => datetime(payload["expires_at"]),
          "quote_id" => payload["source_id"],
          "customer_id" => customer.id,
          "approval_status" => "draft",
          "lines" => Enum.map(lines, &direct_line(&1, []))
        })

      QuoteWorkflow.process(tenant, workflow_payload, direct_opts(:quote, actor, command_key, []))
    end
  end

  defp valid_lines?(lines), do: is_list(lines) and lines != [] and Enum.all?(lines, &is_map/1)

  defp direct_line(%{"line_type" => "tax"} = line, _extra_keys) do
    Map.take(
      line,
      ~w(line_key description amount line_type tax_rate taxable_amount tax_amount tax_status)
    )
  end

  defp direct_line(line, extra_keys) do
    amount = line["amount"]

    line
    |> Map.take(["line_key", "description", "amount", "tax_status" | extra_keys])
    |> Map.merge(%{
      "line_type" => "product",
      "quantity" => presence(line["quantity"]) || "1",
      "unit_amount" => presence(line["unit_amount"]) || amount
    })
  end

  defp tax_line?(line), do: line["line_type"] == "tax"

  defp put_metadata(payload, key, value),
    do: Map.update(payload, "metadata", %{key => value}, &Map.put(&1 || %{}, key, value))

  defp put_charge_account(lines, account_id) do
    Enum.map(lines, fn line ->
      if tax_line?(line), do: line, else: Map.put(line, "account_id", account_id)
    end)
  end

  # A party named on the document but unknown to the company is created like `/v1/vendors` does.
  defp ensure_party(tenant, task, resource, id, name, actor) do
    case authorize_party(tenant.id, resource, id, name) do
      {:ok, nil, _read} when name in [nil, ""] ->
        {:error, :document_approval_party_required}

      {:ok, nil, _read} ->
        create_party(tenant, task, resource, name, actor)

      {:ok, entity, _read} ->
        {:ok, entity}

      {:error, _reason} = error ->
        error
    end
  end

  defp create_party(tenant, task, resource, name, actor) do
    {suffix, create} =
      if resource == Vendor,
        do: {"vendor", &Ledger.create_canonical_vendor/2},
        else: {"customer", &Finance.create_canonical_customer/2}

    create.(
      %{
        tenant_id: tenant.id,
        canonical: %{
          "source_system" => "ui",
          "source_id" => "document-review:#{task.id}:#{suffix}",
          "name" => name
        }
      },
      tenant: tenant.id,
      actor: actor
    )
  end

  defp direct_opts(kind, actor, command_key, provenance) do
    [
      actor: actor,
      actor_provenance:
        Keyword.merge(
          [
            surface: :ui,
            action: :create,
            idempotency_scope: "document-review:#{kind}:create",
            idempotency_key: command_key,
            correlation_id: command_key,
            executor_id: "Backfill.Inbox.DocumentApproval/#{kind}/create"
          ],
          provenance
        ),
      quarantine?: false,
      reactor_async?: false,
      workflow_tracking?: false
    ]
  end

  defp resolve_direct_task(
         %Task{status: :resolved} = task,
         _kind,
         _result,
         _actor,
         _tenant_id,
         _key,
         _extra
       ),
       do: {:ok, task}

  defp resolve_direct_task(
         task,
         kind,
         %{document_id: document_id},
         actor,
         tenant_id,
         command_key,
         extra
       ) do
    notes =
      "document-approval:v1:#{kind}:#{CanonicalJSON.sha256(%{"key" => command_key})}:#{document_id}" <>
        Keyword.get(extra, :notes_suffix, "")

    with %CanonicalVersion{} = version <- lock_target_head(tenant_id, document_id),
         state =
           kind
           |> completed_target_state(%{id: document_id}, version, command_key)
           |> then(&if(proof = extra[:proof], do: Map.put(&1, "proof", proof), else: &1)),
         completion = %{
           "schema_version" => @schema_version,
           "state" => state,
           "digest" => CanonicalJSON.sha256(%{"document_approval_completion" => state})
         },
         metadata =
           (task.metadata || %{})
           |> Map.put(@completion_key, completion)
           |> Map.merge(Keyword.get(extra, :metadata, %{})),
         {:ok, task} <-
           Inbox.update_task(task, %{metadata: metadata}, tenant: tenant_id, actor: actor) do
      Inbox.resolve_task(
        task,
        %{resolved_by_id: Actor.user_id(actor), resolution_notes: notes},
        tenant: tenant_id,
        actor: actor
      )
    else
      nil -> {:error, :document_approval_target_changed}
      {:error, _reason} = error -> error
    end
  end

  defp datetime(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> DateTime.new!(date, ~T[00:00:00]) |> DateTime.to_iso8601()
      {:error, _reason} -> value
    end
  end

  defp datetime(value), do: value

  defp presence(value) when value in [nil, ""], do: nil
  defp presence(value), do: value

  defp lock_task(tenant_id, task_id) do
    Task
    |> where([task], task.tenant_id == ^tenant_id and task.id == ^task_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp lock_upload(tenant_id, upload_id) when is_binary(upload_id) do
    Upload
    |> where([upload], upload.tenant_id == ^tenant_id and upload.id == ^upload_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp lock_upload(_tenant_id, _upload_id), do: nil

  # Returns the verified bytes so the approved record is attached to exactly the
  # file the extraction evidence was bound to.
  defp verify_blob(upload) do
    Uploads.with_blob(upload, fn path ->
      with :ok <- DocumentExtractionEvidence.verify_blob(upload, path) do
        File.read(path)
      end
    end)
  rescue
    _error -> {:error, :document_approval_file_unavailable}
  end

  defp verify_document_kind(:invoice, %{"document_type" => "invoice"}), do: :ok
  defp verify_document_kind(:expense, %{"document_type" => "receipt"}), do: :ok

  defp verify_document_kind(:vendor_bill, %{"document_type" => type})
       when type in ["invoice", "receipt"],
       do: :ok

  defp verify_document_kind(:quote, %{"document_type" => "quote"}), do: :ok
  defp verify_document_kind(_kind, _result), do: {:error, :document_approval_kind_changed}

  defp verify_task_state(%Task{status: status}, _kind, _actor)
       when status in [:open, :in_progress],
       do: :ok

  defp verify_task_state(%Task{status: :resolved} = task, kind, actor) do
    prefix = "document-approval:v1:#{kind}:"

    if task.resolution_type == :completed and task.resolved_by_id == Actor.user_id(actor) and
         is_binary(task.resolution_notes) and String.starts_with?(task.resolution_notes, prefix),
       do: :ok,
       else: {:error, :document_approval_task_terminal}
  end

  defp verify_task_state(_task, _kind, _actor), do: {:error, :document_approval_task_terminal}

  defp authorize_payload(tenant_id, :invoice, payload) do
    lines = Map.get(payload, "lines", [])
    customer_id = Map.get(payload, "customer_id")
    customer_name = Map.get(payload, "customer_name")

    with true <- is_list(lines) and lines != [] and Enum.all?(lines, &is_map/1),
         {:ok, accounts} <- authorize_accounts(tenant_id, Enum.map(lines, & &1["account_id"])),
         {:ok, customer, customer_read} <-
           authorize_party(tenant_id, Customer, customer_id, customer_name) do
      payload =
        if customer,
          do:
            payload
            |> Map.put("customer_id", customer.id)
            |> Map.put("customer_name", customer.name),
          else: payload

      {:ok, payload,
       %{
         "accounts" => Enum.map(accounts, &account_snapshot/1),
         "customer" => customer_read
       }}
    else
      false -> {:error, :document_approval_invoice_lines_required}
      {:error, _reason} = error -> error
    end
  end

  defp authorize_payload(tenant_id, :expense, payload) do
    lines = Map.get(payload, "lines", [])
    expense_account_id = Map.get(payload, "expense_account_id")
    payment_account_id = Map.get(payload, "payment_account_id")
    vendor_id = Map.get(payload, "vendor_id")
    vendor_name = Map.get(payload, "vendor_name")

    with true <- is_list(lines) and lines != [] and Enum.all?(lines, &is_map/1),
         {:ok, accounts} <-
           authorize_accounts(
             tenant_id,
             [expense_account_id, payment_account_id] ++
               (lines
                |> Enum.reject(&tax_line?/1)
                |> Enum.map(&Map.get(&1, "expense_account_id")))
           ),
         {:ok, vendor, vendor_read} <-
           authorize_party(tenant_id, Vendor, vendor_id, vendor_name) do
      payload =
        if vendor,
          do: payload |> Map.put("vendor_id", vendor.id) |> Map.put("vendor_name", vendor.name),
          else: payload

      {:ok, payload,
       %{
         "accounts" => Enum.map(accounts, &account_snapshot/1),
         "vendor" => vendor_read
       }}
    else
      false -> {:error, :document_approval_expense_lines_required}
      {:error, _reason} = error -> error
    end
  end

  defp authorize_accounts(tenant_id, account_ids) do
    account_ids = Enum.uniq(account_ids)

    if account_ids == [] or Enum.any?(account_ids, &(Ecto.UUID.cast(&1) == :error)) do
      {:error, :document_approval_account_id_required}
    else
      accounts =
        Account
        |> where(
          [account],
          account.tenant_id == ^tenant_id and account.id in ^account_ids and
            account.active == true
        )
        |> order_by([account], account.id)
        |> lock("FOR SHARE")
        |> Repo.all()

      if Enum.map(accounts, & &1.id) |> MapSet.new() == MapSet.new(account_ids),
        do: {:ok, accounts},
        else: {:error, :document_approval_account_changed}
    end
  end

  defp authorize_party(tenant_id, resource, id, submitted_name) when id not in [nil, ""] do
    with {:ok, _uuid} <- Ecto.UUID.cast(id),
         entity when not is_nil(entity) <-
           resource
           |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
           |> lock("FOR SHARE")
           |> Repo.one(),
         true <- submitted_name in [nil, "", entity.name] do
      {:ok, entity,
       %{
         "lookup" => %{"id" => id, "name_or_source_id" => nil},
         "record" => entity_snapshot(entity)
       }}
    else
      :error -> {:error, :document_approval_reference_invalid}
      _changed -> {:error, :document_approval_reference_changed}
    end
  end

  defp authorize_party(_tenant_id, _resource, _id, submitted_name)
       when submitted_name in [nil, ""] do
    {:ok, nil, %{"lookup" => %{"id" => nil, "name_or_source_id" => nil}, "record" => nil}}
  end

  defp authorize_party(tenant_id, resource, _id, submitted_name) do
    matches =
      resource
      |> where(
        [entity],
        entity.tenant_id == ^tenant_id and
          (entity.name == ^submitted_name or entity.source_id == ^submitted_name)
      )
      |> order_by([entity], entity.id)
      |> limit(2)
      |> lock("FOR SHARE")
      |> Repo.all()

    read = %{
      "lookup" => %{"id" => nil, "name_or_source_id" => submitted_name},
      "record" => nil
    }

    case matches do
      [] -> {:ok, nil, read}
      [entity] -> {:ok, entity, Map.put(read, "record", entity_snapshot(entity))}
      _ambiguous -> {:error, :document_approval_reference_changed}
    end
  end

  defp build_source_evidence(%{
         tenant: tenant,
         task: task,
         upload: upload,
         kind: kind,
         payload: payload,
         reads: reads,
         actor: actor,
         request_identity: request_identity,
         authority: authority,
         command_key: command_key
       }) do
    target_locator = target_locator(payload)
    reads = bind_authoritative_reads(kind, payload, reads)

    state = %{
      "tenant_id" => tenant.id,
      "document_kind" => Atom.to_string(kind),
      "task_id" => task.id,
      "task_authority_digest" => authority["authority_digest"],
      "upload_id" => upload.id,
      "file" => authority["file"],
      "extraction" => authority["extraction"],
      "source" => source_binding(authority),
      "actor" => actor_binding(actor, request_identity),
      "reviewed_payload_digest" => CanonicalJSON.sha256(payload),
      "authoritative_reads" => reads,
      "target" => %{"locator" => target_locator, "expected_head" => nil},
      "command" => %{
        "resource" => "finance.#{kind}",
        "action" => "create",
        "surface" => "ui",
        "payload_digest" => CanonicalJSON.sha256(payload),
        "target_locator" => target_locator,
        "expected_base_version_id" => nil,
        "expected_base_content_hash" => nil
      },
      "command_key_digest" => CanonicalJSON.sha256(%{"command_key" => command_key})
    }

    evidence = %{
      "kind" => "document_review_approval",
      "schema_version" => @schema_version,
      "state" => state,
      "digest" => CanonicalJSON.sha256(%{"document_review_approval" => state})
    }

    binding = %{
      tenant_id: tenant.id,
      kind: kind,
      payload: payload,
      actor: actor,
      request_identity: request_identity,
      authority: authority
    }

    if valid_approval_binding?(evidence, binding),
      do: {:ok, evidence},
      else: {:error, :invalid_evidence}
  end

  defp target_locator(payload) do
    source_id = Map.fetch!(payload, "source_id")

    %{
      "connection_id" => Map.get(payload, "connection_id"),
      "source_system" => "ui",
      "source_id" => source_id
    }
  end

  defp prepare_payload(payload, tenant, task, kind) do
    source_id = "document-review:#{task.id}:#{kind}"

    payload
    |> Map.put("source_system", "ui")
    |> Map.put("source_id", source_id)
    |> Map.put(if(kind == :invoice, do: "invoice_id", else: "expense_id"), source_id)
    |> ConnectionDefaults.put_api_connection_id(tenant)
  end

  defp canonical_approval_payload(:invoice, payload),
    do: InvoiceReactor.canonical_payload(payload)

  defp canonical_approval_payload(:expense, payload),
    do: ExpenseReactor.canonical_payload(payload)

  defp canonical_command_payload(:invoice, payload),
    do: InvoiceCodec.command_input_payload(payload)

  defp canonical_command_payload(:expense, payload),
    do: ExpenseCodec.command_input_payload(payload)

  defp verify_target(tenant_id, task, kind, payload, command_key) do
    resource = if kind == :invoice, do: Invoice, else: Expense
    source_id = Map.fetch!(payload, "source_id")
    connection_id = Map.fetch!(payload, "connection_id")

    target = lock_target(resource, tenant_id, source_id, connection_id)

    verify_target_state(
      task.status,
      target,
      Map.get(task.metadata || %{}, @completion_key),
      tenant_id,
      kind,
      command_key
    )
  end

  defp lock_target(resource, tenant_id, source_id, connection_id) do
    resource
    |> where(
      [document],
      document.tenant_id == ^tenant_id and document.source_system == "ui" and
        document.source_id == ^source_id and document.connection_id == ^connection_id
    )
    |> lock("FOR SHARE")
    |> Repo.one()
  end

  defp verify_target_state(status, nil, nil, _tenant_id, _kind, _command_key)
       when status in [:open, :in_progress],
       do: :ok

  defp verify_target_state(:resolved, target, completion, tenant_id, kind, command_key)
       when not is_nil(target) and is_map(completion),
       do: verify_completed_target(tenant_id, target, completion, kind, command_key)

  defp verify_target_state(_status, _target, _completion, _tenant_id, _kind, _command_key),
    do: {:error, :document_approval_target_changed}

  defp verify_completed_target(tenant_id, target, completion, kind, command_key) do
    state = completion["state"]

    with true <- completion["schema_version"] == @schema_version and is_map(state),
         true <-
           completion["digest"] ==
             CanonicalJSON.sha256(%{"document_approval_completion" => state}),
         %CanonicalVersion{} = version <- lock_target_head(tenant_id, target.id),
         true <- completed_target_state(kind, target, version, command_key) == state do
      :ok
    else
      _changed -> {:error, :document_approval_target_changed}
    end
  end

  defp lock_target_head(tenant_id, document_id) do
    CanonicalVersion
    |> where(
      [row],
      row.tenant_id == ^tenant_id and row.document_id == ^document_id and row.latest == true
    )
    |> lock("FOR SHARE")
    |> Repo.one()
  end

  defp completed_target_state(kind, target, version, command_key) do
    %{
      "document_kind" => Atom.to_string(kind),
      "document_id" => target.id,
      "document_version_id" => version.id,
      "mutation_id" => version.mutation_id,
      "canonical_content_hash" => version.canonical_content_hash,
      "command_key_digest" => CanonicalJSON.sha256(%{"command_key" => command_key})
    }
  end

  defp run_workflow(
         tenant,
         kind,
         workflow_payload,
         canonical_payload,
         actor,
         request_identity,
         evidence,
         command_key
       ) do
    provenance = [
      surface: :ui,
      action: :create,
      idempotency_key: command_key,
      idempotency_scope: "document-review:#{kind}:create",
      correlation_id: evidence["digest"],
      executor_id: "Backfill.Inbox.DocumentApproval/#{kind}/create"
    ]

    opts = [
      actor: actor,
      actor_provenance: provenance,
      command_action: :create,
      quarantine?: false,
      reactor_async?: false,
      source_evidence: evidence,
      source_evidence_input: canonical_payload,
      source_evidence_request_identity: request_identity,
      workflow_tracking?: false
    ]

    case kind do
      :invoice -> InvoiceWorkflow.process(tenant, workflow_payload, opts)
      :expense -> ExpenseWorkflow.process(tenant, workflow_payload, opts)
    end
  end

  # The reviewed upload is the record's source document: copy it into attachment
  # storage, record an Attachment row, and set the inline columns the detail pages
  # render. An exact retry finds the row it already wrote and attaches nothing new.
  defp attach_source_file(tenant_id, kind, upload, blob, result, actor) do
    record_type = Atom.to_string(kind)
    document_id = Map.fetch!(result, :document_id)
    opts = [tenant: tenant_id, actor: actor]

    already_attached? =
      Attachment
      |> where(
        [row],
        row.tenant_id == ^tenant_id and row.record_type == ^record_type and
          row.record_id == ^document_id and
          fragment("?->>'source_upload_id' = ?", row.meta, ^upload.id)
      )
      |> Repo.exists?()

    if already_attached? do
      :ok
    else
      attachment = %{
        tenant_id: tenant_id,
        record_type: record_type,
        record_id: document_id,
        kind: if(kind == :expense, do: "receipt", else: "attachment"),
        filename: upload.filename,
        content_type: upload.content_type,
        byte_size: byte_size(blob),
        meta: %{"source" => "document_review", "source_upload_id" => upload.id}
      }

      persist_source_attachment(attachment, blob, kind, opts)
    end
  end

  defp persist_source_attachment(attachment, blob, kind, opts) do
    case Storage.put_record_attachment(
           attachment.tenant_id,
           attachment.record_type,
           attachment.record_id,
           Ecto.UUID.generate(),
           attachment.filename,
           blob
         ) do
      {:ok, %{key: key}} ->
        with {:ok, _attachment} <-
               Document.create_attachment(Map.put(attachment, :storage_path, key), opts),
             {:ok, _record} <- attach_inline(kind, attachment.record_id, attachment, key, opts) do
          :ok
        else
          {:error, reason} ->
            _ = Storage.delete_attachment(key)
            {:error, {:document_approval_attachment_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:document_approval_attachment_failed, reason}}
    end
  end

  defp attach_inline(:invoice, document_id, attachment, key, opts) do
    with {:ok, invoice} <- Finance.get_canonical_invoice(document_id, opts) do
      Finance.attach_invoice_file(
        invoice,
        %{
          attachment_url: nil,
          attachment_filename: attachment.filename,
          attachment_content_type: attachment.content_type,
          attachment_storage_path: key
        },
        opts
      )
    end
  end

  defp attach_inline(kind, _document_id, _attachment, _key, _opts) when kind in @direct_kinds,
    do: {:ok, nil}

  defp attach_inline(:expense, document_id, attachment, key, opts) do
    with {:ok, expense} <- Finance.get_expense(document_id, opts) do
      Finance.attach_expense_receipt(
        expense,
        %{
          receipt_url: nil,
          receipt_filename: attachment.filename,
          receipt_content_type: attachment.content_type,
          receipt_storage_path: key
        },
        opts
      )
    end
  end

  defp resolve_task(%Task{status: :resolved} = task, _kind, _result, _actor, _tenant_id, _key),
    do: {:ok, task}

  defp resolve_task(task, kind, result, actor, tenant_id, command_key) do
    document_id = Map.get(result, :document_id) || Map.get(result, "document_id")

    notes =
      "document-approval:v1:#{kind}:#{CanonicalJSON.sha256(%{"key" => command_key})}:#{document_id}"

    with {:ok, completion} <- completion_evidence(tenant_id, kind, result, command_key),
         {:ok, task} <-
           Inbox.update_task(
             task,
             %{metadata: Map.put(task.metadata || %{}, @completion_key, completion)},
             tenant: tenant_id,
             actor: actor
           ) do
      Inbox.resolve_task(
        task,
        %{resolved_by_id: Actor.user_id(actor), resolution_notes: notes},
        tenant: tenant_id,
        actor: actor
      )
    end
  end

  defp completion_evidence(tenant_id, kind, result, command_key) do
    document_id = Map.fetch!(result, :document_id)
    version_id = Map.fetch!(result, :document_version_id)
    mutation_id = Map.fetch!(result, :mutation_id)

    with %CanonicalVersion{} = version <-
           CanonicalVersion
           |> where(
             [row],
             row.tenant_id == ^tenant_id and row.id == ^version_id and
               row.document_id == ^document_id and row.mutation_id == ^mutation_id and
               row.latest == true
           )
           |> lock("FOR SHARE")
           |> Repo.one(),
         %CanonicalMutation{} <-
           CanonicalMutation
           |> where(
             [row],
             row.tenant_id == ^tenant_id and row.id == ^mutation_id and
               row.document_id == ^document_id and row.result_version_id == ^version_id
           )
           |> lock("FOR SHARE")
           |> Repo.one() do
      state = %{
        "document_kind" => Atom.to_string(kind),
        "document_id" => document_id,
        "document_version_id" => version_id,
        "mutation_id" => mutation_id,
        "canonical_content_hash" => version.canonical_content_hash,
        "command_key_digest" => CanonicalJSON.sha256(%{"command_key" => command_key})
      }

      {:ok,
       %{
         "schema_version" => @schema_version,
         "state" => state,
         "digest" => CanonicalJSON.sha256(%{"document_approval_completion" => state})
       }}
    else
      nil -> {:error, :document_approval_target_changed}
    end
  end

  defp command_key(task, kind, authority) do
    CanonicalJSON.sha256(%{
      "task_id" => task.id,
      "kind" => Atom.to_string(kind),
      "authority_digest" => authority["authority_digest"]
    })
  end

  defp approval_transaction(tenant, task_id, kind, reviewed_payload, actor, request_identity) do
    TenantContext.with(tenant.id, fn ->
      run_approval_transaction(tenant, task_id, kind, reviewed_payload, actor, request_identity)
    end)
  end

  defp run_approval_transaction(tenant, task_id, kind, reviewed_payload, actor, request_identity) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)

      finish_approval(
        approve_locked(tenant, task_id, kind, reviewed_payload, actor, request_identity)
      )
    end)
    |> Repo.unwrap_transaction()
  end

  defp finish_approval({:ok, result}), do: {:ok, result}
  defp finish_approval({:error, reason}), do: Repo.rollback(reason)

  defp account_snapshot(account) do
    %{
      "account_id" => account.id,
      "tenant_id" => account.tenant_id,
      "active" => account.active,
      "slot" => account.slot,
      "type" => account.type
    }
  end

  defp entity_snapshot(nil), do: nil

  defp entity_snapshot(entity) do
    %{"id" => entity.id, "tenant_id" => entity.tenant_id, "name" => entity.name}
  end

  defp validate_actor(%Actor{} = actor, tenant_id) do
    valid? =
      Actor.user_id(actor) not in [nil, ""] and Actor.tenant_id(actor) == tenant_id and
        Actor.tenant_user_id(actor) not in [nil, ""] and
        actor.tenant_user.user_id == actor.user.id and
        actor.tenant_user.tenant_id == tenant_id and actor.tenant_user.invite_status == :accepted and
        actor.role in [:admin, :accountant, :member]

    if valid?, do: :ok, else: {:error, :document_approval_actor_unauthorized}
  end

  defp validate_actor(_actor, _tenant_id), do: {:error, :document_approval_actor_unauthorized}

  defp reconstruct_actor(tenant_id, user_id, tenant_user_id) do
    with %User{} = user <-
           User
           |> where([row], row.id == ^user_id)
           |> lock("FOR SHARE")
           |> Repo.one(),
         %Tenant{} = tenant <-
           Tenant
           |> where([row], row.id == ^tenant_id)
           |> lock("FOR SHARE")
           |> Repo.one(),
         %TenantUser{} = tenant_user <-
           TenantUser
           |> where(
             [row],
             row.tenant_id == ^tenant_id and row.id == ^tenant_user_id and
               row.user_id == ^user_id and row.invite_status == :accepted and
               row.role in [:admin, :accountant, :member]
           )
           |> lock("FOR SHARE")
           |> Repo.one() do
      {:ok, tenant, Actor.new(user, tenant, tenant_user)}
    else
      nil -> {:error, :document_approval_actor_changed}
    end
  end

  defp validate_request_identity(%{request_id: request_id, session_digest: session_digest})
       when is_binary(request_id) and request_id != "" and is_binary(session_digest) and
              session_digest != "",
       do: :ok

  defp validate_request_identity(_identity), do: {:error, :document_approval_request_invalid}

  defp bind_authoritative_reads(kind, payload, reads) do
    account_field = if kind == :invoice, do: "account_id", else: "expense_account_id"

    line_reads =
      payload
      |> Map.fetch!("lines")
      |> Enum.with_index()
      |> Enum.map(fn {line, ordinal} ->
        %{
          "ordinal" => ordinal,
          "line_key" => Map.fetch!(line, "line_key"),
          # Fork: a tax line has no account.
          "account_id" => if(tax_line?(line), do: nil, else: Map.fetch!(line, account_field))
        }
      end)

    account_ids = reads["accounts"] |> Enum.map(& &1["account_id"]) |> Enum.sort()

    header_accounts =
      if kind == :expense do
        %{
          "expense_account_id" => Map.fetch!(payload, "expense_account_id"),
          "payment_account_id" => Map.fetch!(payload, "payment_account_id")
        }
      else
        %{}
      end

    reads
    |> Map.put("account_ids", account_ids)
    |> Map.put("header_accounts", header_accounts)
    |> Map.put("lines", line_reads)
  end

  defp actor_binding(actor, request_identity) do
    %{
      "tenant_id" => Actor.tenant_id(actor),
      "user_id" => Actor.user_id(actor),
      "tenant_user_id" => Actor.tenant_user_id(actor),
      "membership_role" => Atom.to_string(actor.role),
      "membership_status" => Atom.to_string(actor.tenant_user.invite_status),
      "request_id" => request_identity.request_id,
      "session_digest" => request_identity.session_digest
    }
  end

  defp source_binding(authority) do
    %{
      "task" => authority["task"],
      "authority_digest" => authority["authority_digest"],
      "file_digest" => CanonicalJSON.sha256(authority["file"]),
      "extraction_digest" => CanonicalJSON.sha256(authority["extraction"])
    }
  end
end
