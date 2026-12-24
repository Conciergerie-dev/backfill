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
  alias Backfill.Domains.{Document, Finance, Inbox, Ledger, Procurement}
  alias Backfill.Finance.{BankTransactionMutationService, VendorBillAutoPost}
  alias Backfill.Finance.QontoAutomation
  alias Backfill.Inbox.DocumentApproval.{Evidence, ExtractedBill, QontoMatch}
  alias Backfill.Permissions

  alias Backfill.Inbound.Finance.{
    ExpenseReactor,
    ExpenseWorkflow,
    InvoiceReactor,
    InvoiceWorkflow,
    QuoteWorkflow,
    VendorBillWorkflow
  }

  alias Backfill.Inbound.Payloads.VendorBill, as: VendorBillPayload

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
         {:ok, blob} <- verify_blob(upload) do
      case ui_qonto_or_retry(tenant, task, upload, blob, kind, reviewed_payload, verified, actor) do
        {:handled, outcome} ->
          outcome

        :continue ->
          continue_canonical_approve(%{
            tenant: tenant,
            task: task,
            upload: upload,
            blob: blob,
            kind: kind,
            reviewed_payload: reviewed_payload,
            verified: verified,
            actor: actor,
            request_identity: request_identity
          })
      end
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp continue_canonical_approve(%{
         tenant: tenant,
         task: task,
         upload: upload,
         blob: blob,
         kind: kind,
         reviewed_payload: reviewed_payload,
         verified: verified,
         actor: actor,
         request_identity: request_identity
       }) do
    with :ok <- verify_task_state(task, kind, actor),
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
    end
  end

  defp run_direct_transaction(tenant, task_id, kind, reviewed_payload, actor) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      finish_approval(approve_direct_locked(tenant, task_id, kind, reviewed_payload, actor))
    end)
    |> Repo.unwrap_transaction()
    |> maybe_run_vat_switch()
  end

  defp approve_direct_locked(tenant, task_id, kind, reviewed_payload, actor) do
    with {:ok, tenant, actor} <-
           reconstruct_actor(tenant.id, Actor.user_id(actor), Actor.tenant_user_id(actor)),
         %Task{} = task <- lock_task(tenant.id, task_id),
         %Upload{} = upload <- lock_upload(tenant.id, task.source_id),
         {:ok, verified} <- DocumentExtractionEvidence.verify(task, upload),
         :ok <- verify_document_kind(kind, verified.result),
         {:ok, blob} <- verify_blob(upload) do
      case ui_qonto_or_retry(tenant, task, upload, blob, kind, reviewed_payload, verified, actor) do
        {:handled, outcome} ->
          outcome

        :continue ->
          continue_direct_approve(
            tenant,
            task,
            upload,
            blob,
            kind,
            reviewed_payload,
            verified,
            actor
          )
      end
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp continue_direct_approve(
         tenant,
         task,
         upload,
         blob,
         kind,
         reviewed_payload,
         verified,
         actor
       ) do
    with :ok <- verify_task_state(task, kind, actor),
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
    end
  end

  defp ui_qonto_or_retry(
         _tenant,
         %Task{status: :resolved} = task,
         upload,
         _blob,
         kind,
         _payload,
         verified,
         actor
       )
       when kind in [:vendor_bill, :expense] do
    if is_binary(QontoMatch.bank_transaction_id(upload)) do
      case ui_completion(task, actor, verified) do
        {:ok, result} -> {:handled, {:ok, result}}
        :none -> :continue
      end
    else
      :continue
    end
  end

  defp ui_qonto_or_retry(
         tenant,
         %Task{status: status} = task,
         upload,
         blob,
         kind,
         reviewed_payload,
         verified,
         actor
       )
       when status in [:open, :in_progress] and kind in [:vendor_bill, :expense] do
    ctx = %{
      tenant: tenant,
      task: task,
      upload: upload,
      blob: blob,
      kind: kind,
      reviewed_payload: reviewed_payload,
      verified: verified,
      actor: actor,
      proof: direct_proof(:vendor_bill, verified.result)
    }

    total = reviewed_payload["total_amount"] || reviewed_payload["amount"]

    currency =
      presence(reviewed_payload["currency"]) || Map.get(tenant, :functional_currency) || "EUR"

    tenant.id
    |> QontoMatch.resolve(upload, total, currency, lock?: true)
    |> dispatch_ui_qonto_match(ctx)
  end

  defp ui_qonto_or_retry(_tenant, _task, _upload, _blob, _kind, _payload, _verified, _actor),
    do: :continue

  defp dispatch_ui_qonto_match({:ok, {:reconciled_expense, _txn, expense}}, ctx) do
    command_key = command_key(ctx.task, :expense, ctx.verified.authority)

    {:handled,
     attach_to_existing_expense(
       ctx.tenant.id,
       ctx.task,
       ctx.upload,
       ctx.blob,
       expense,
       ctx.actor,
       command_key,
       []
     )}
  end

  defp dispatch_ui_qonto_match({:ok, {:posted_expense, txn, expense}}, ctx) do
    allocation = ui_vat_allocation(ctx.kind, ctx.reviewed_payload)

    total = ctx.reviewed_payload["total_amount"] || ctx.reviewed_payload["amount"]

    case QontoMatch.deductible_vat_decision(
           ctx.tenant,
           ctx.reviewed_payload["lines"],
           allocation,
           ctx.reviewed_payload["tax_amount"],
           total
         ) do
      :no_deductible_vat ->
        command_key = command_key(ctx.task, :expense, ctx.verified.authority)

        {:handled,
         attach_to_existing_expense(
           ctx.tenant.id,
           ctx.task,
           ctx.upload,
           ctx.blob,
           expense,
           ctx.actor,
           command_key,
           []
         )}

      {:error, :vat_deduction_unset} ->
        {:handled, {:error, :vat_deduction_unset}}

      :deductible_vat ->
        {:handled, {:ok, {:vat_switch, build_ui_vat_switch_ctx(ctx, txn)}}}
    end
  end

  defp dispatch_ui_qonto_match({:ok, {:bill_payment, _txn, bill}}, ctx) do
    {:handled,
     attach_to_existing_bill(%{
       tenant: ctx.tenant,
       task: ctx.task,
       upload: ctx.upload,
       blob: ctx.blob,
       bill: bill,
       proof: ctx.proof,
       actor: ctx.actor,
       command_key: command_key(ctx.task, :vendor_bill, ctx.verified.authority),
       provenance: [surface: :ui],
       extra: []
     })}
  end

  defp dispatch_ui_qonto_match({:ok, {:pending, txn}}, %{kind: :vendor_bill} = ctx) do
    outcome =
      with {:ok, result} <-
             continue_direct_approve(
               ctx.tenant,
               ctx.task,
               ctx.upload,
               ctx.blob,
               ctx.kind,
               ctx.reviewed_payload,
               ctx.verified,
               ctx.actor
             ),
           :ok <-
             QontoMatch.link_pending_bank_transaction(
               ctx.tenant.id,
               txn,
               result.document_id,
               ctx.actor
             ) do
        {:ok, Map.put(result, :qonto_action, :linked_pending)}
      end

    {:handled, outcome}
  end

  defp dispatch_ui_qonto_match(_other, _ctx), do: :continue

  defp ui_vat_allocation(:vendor_bill, payload),
    do: get_in(payload, ["metadata", "vat_allocation"]) || "shared"

  defp ui_vat_allocation(_kind, _payload), do: "shared"

  defp build_ui_vat_switch_ctx(ctx, txn) do
    bill_payload =
      ctx.reviewed_payload
      |> normalize_for_vat_switch_bill(ctx.kind)
      |> prepare_direct_payload(ctx.tenant, ctx.task, :vendor_bill)
      |> put_proof(ctx.proof)

    %{
      surface: :ui,
      tenant: ctx.tenant,
      actor: ctx.actor,
      task: ctx.task,
      upload: ctx.upload,
      blob: ctx.blob,
      txn: txn,
      payload: bill_payload,
      vendor: nil,
      proof: ctx.proof,
      command_key: command_key(ctx.task, :vendor_bill, ctx.verified.authority),
      verified: ctx.verified,
      provenance: [],
      extra: [proof: ctx.proof]
    }
  end

  defp ui_completion(
         %Task{status: :resolved, resolution_type: :completed, metadata: metadata} = task,
         actor,
         verified
       ) do
    with %{"state" => %{"document_kind" => kind, "document_id" => doc_id} = state} = completion <-
           Map.get(metadata || %{}, @completion_key),
         true <- valid_completion_envelope?(completion),
         true <- task.resolved_by_id == Actor.user_id(actor),
         true <- kind in ["vendor_bill", "expense"],
         true <- completion_authority_matches?(task, kind, state, verified),
         true <- completed_record?(task.tenant_id, completion_kind_atom(kind), doc_id) do
      {:ok, %{document_id: doc_id, record_type: kind}}
    else
      _other -> :none
    end
  end

  defp ui_completion(_task, _actor, _verified), do: :none

  defp valid_completion_envelope?(%{"schema_version" => @schema_version, "state" => state} = env)
       when is_map(state) do
    env["digest"] == CanonicalJSON.sha256(%{"document_approval_completion" => state})
  end

  defp valid_completion_envelope?(_other), do: false

  defp completion_authority_matches?(task, kind, state, %{authority: authority}) do
    expected_key = command_key(task, completion_kind_atom(kind), authority)
    state["command_key_digest"] == CanonicalJSON.sha256(%{"command_key" => expected_key})
  end

  defp completion_authority_matches?(_task, _kind, _state, _verified), do: false

  defp attach_to_existing_expense(
         tenant_id,
         task,
         upload,
         blob,
         expense,
         actor,
         command_key,
         extra
       ) do
    result = %{document_id: expense.id}

    with :ok <- attach_source_file(tenant_id, :expense, upload, blob, result, actor),
         {:ok, _task} <-
           resolve_direct_task(task, :expense, result, actor, tenant_id, command_key, extra) do
      {:ok,
       %{
         document_id: expense.id,
         record_type: "expense",
         merged: true,
         qonto_action: :attached_expense
       }}
    end
  end

  defp attach_to_existing_bill(%{
         tenant: tenant,
         task: task,
         upload: upload,
         blob: blob,
         bill: bill,
         proof: proof,
         actor: actor,
         command_key: command_key,
         provenance: provenance,
         extra: extra
       }) do
    result = %{document_id: bill.id}

    with %VendorBill{} = locked_bill <- lock_vendor_bill(tenant.id, bill.id),
         {:ok, _upgraded} <-
           maybe_upgrade_bill_proof(tenant, locked_bill, proof, actor, command_key, provenance),
         :ok <- attach_source_file(tenant.id, :vendor_bill, upload, blob, result, actor),
         {:ok, _task} <-
           resolve_direct_task(
             task,
             :vendor_bill,
             result,
             actor,
             tenant.id,
             command_key,
             Keyword.put(extra, :proof, proof)
           ) do
      {:ok,
       %{
         document_id: bill.id,
         record_type: "vendor_bill",
         merged: true,
         qonto_action: :attached_bill
       }}
    else
      nil -> {:error, :document_approval_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp lock_vendor_bill(tenant_id, bill_id) do
    VendorBill
    |> where([b], b.tenant_id == ^tenant_id and b.id == ^bill_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp maybe_upgrade_bill_proof(tenant, bill, "invoice", actor, command_key, provenance) do
    if ExtractedBill.bill_proof(bill) == "receipt" do
      upgrade_bill_proof(tenant, bill, actor, command_key, provenance)
    else
      {:ok, %{document_id: bill.id, merged: true}}
    end
  end

  defp maybe_upgrade_bill_proof(_tenant, bill, _proof, _actor, _command_key, _provenance),
    do: {:ok, %{document_id: bill.id, merged: true}}

  # Approved bills update metadata["proof"] off-ledger so no RunPoliciesWorker job or GL reversal runs.
  defp upgrade_bill_proof(
         tenant,
         %VendorBill{approval_status: :approved} = bill,
         actor,
         _key,
         _prov
       ) do
    with {:ok, _updated} <-
           Procurement.upgrade_vendor_bill_proof(bill, tenant: tenant.id, actor: actor) do
      {:ok, %{document_id: bill.id, merged: true}}
    end
  end

  defp upgrade_bill_proof(tenant, bill, actor, command_key, provenance),
    do: upgrade_proof(tenant, bill, actor, command_key, provenance)

  defp run_extracted_transaction(tenant_id, task_id, actor, request_identity) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)
      finish_approval(approve_extracted_locked(tenant_id, task_id, actor, request_identity))
    end)
    |> Repo.unwrap_transaction()
    |> maybe_run_vat_switch()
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
           authorize_party(tenant.id, Vendor, nil, payload["vendor_name"]) do
      approve_extracted_with_qonto(%{
        tenant: tenant,
        task: task,
        upload: upload,
        blob: blob,
        payload: ExtractedBill.in_debited_euros(payload, tenant.id, upload, vendor),
        vendor: vendor,
        proof: proof,
        actor: actor,
        verified: verified,
        command_key: command_key,
        provenance: api_provenance(request_identity),
        request_identity: request_identity
      })
    end
  end

  defp approve_extracted_with_qonto(ctx) do
    case QontoMatch.resolve(
           ctx.tenant.id,
           ctx.upload,
           ctx.payload["total_amount"],
           ctx.payload["currency"],
           lock?: true
         ) do
      {:ok, {:reconciled_expense, _txn, expense}} ->
        attach_api_expense(ctx, expense)

      {:ok, {:posted_expense, txn, expense}} ->
        handle_api_posted_expense(ctx, txn, expense)

      {:ok, {:bill_payment, _txn, bill}} ->
        attach_to_existing_bill(%{
          tenant: ctx.tenant,
          task: ctx.task,
          upload: ctx.upload,
          blob: ctx.blob,
          bill: bill,
          proof: ctx.proof,
          actor: ctx.actor,
          command_key: ctx.command_key,
          provenance: ctx.provenance,
          extra: [
            metadata: %{
              "api_approval" =>
                api_approval(ctx.actor, ctx.request_identity, ctx.proof, %{merged: true})
            },
            notes_suffix: ":api-client:#{ctx.actor.api_client_id}"
          ]
        })

      {:ok, {:pending, txn}} ->
        with {:ok, outcome} <- approve_extracted_standard(ctx),
             :ok <-
               QontoMatch.link_pending_bank_transaction(
                 ctx.tenant.id,
                 txn,
                 outcome.document_id,
                 ctx.actor
               ) do
          {:ok, outcome}
        end

      _other ->
        approve_extracted_standard(ctx)
    end
  end

  defp attach_api_expense(ctx, expense) do
    expense_key = command_key(ctx.task, :expense, ctx.verified.authority)

    attach_to_existing_expense(
      ctx.tenant.id,
      ctx.task,
      ctx.upload,
      ctx.blob,
      expense,
      ctx.actor,
      expense_key,
      metadata: %{
        "api_approval" =>
          api_approval(ctx.actor, ctx.request_identity, ctx.proof, %{merged: true})
      },
      notes_suffix: ":api-client:#{ctx.actor.api_client_id}"
    )
  end

  defp handle_api_posted_expense(ctx, txn, expense) do
    allocation = ExtractedBill.vat_allocation(ctx.tenant.id, ctx.vendor)

    case QontoMatch.deductible_vat_decision(
           ctx.tenant,
           ctx.payload["lines"],
           allocation,
           ctx.payload["tax_amount"],
           ctx.payload["total_amount"]
         ) do
      :no_deductible_vat ->
        attach_api_expense(ctx, expense)

      {:error, :vat_deduction_unset} ->
        {:error, :vat_deduction_unset}

      :deductible_vat ->
        {:ok,
         {:vat_switch,
          %{
            surface: :api,
            tenant: ctx.tenant,
            actor: ctx.actor,
            task: ctx.task,
            upload: ctx.upload,
            blob: ctx.blob,
            txn: txn,
            payload: put_metadata(ctx.payload, "vat_allocation", allocation),
            vendor: ctx.vendor,
            proof: ctx.proof,
            command_key: ctx.command_key,
            provenance: ctx.provenance,
            extra: [
              proof: ctx.proof,
              metadata: %{
                "api_approval" =>
                  api_approval(ctx.actor, ctx.request_identity, ctx.proof, %{merged: false})
              },
              notes_suffix: ":api-client:#{ctx.actor.api_client_id}"
            ]
          }}}
    end
  end

  defp approve_extracted_standard(ctx) do
    %{
      tenant: tenant,
      task: task,
      upload: upload,
      blob: blob,
      proof: proof,
      actor: actor,
      command_key: command_key,
      request_identity: request_identity
    } = ctx

    with {:ok, outcome} <-
           api_bill(ctx),
         result = %{document_id: outcome.document_id},
         :ok <- attach_source_file(tenant.id, :vendor_bill, upload, blob, result, actor),
         {:ok, _task} <-
           resolve_direct_task(task, :vendor_bill, result, actor, tenant.id, command_key,
             proof: proof,
             metadata: %{"api_approval" => api_approval(actor, request_identity, proof, outcome)},
             notes_suffix: ":api-client:#{actor.api_client_id}"
           ) do
      {:ok,
       %{document_id: outcome.document_id, record_type: "vendor_bill", merged: outcome.merged}}
    end
  end

  # Before creating anything, a receipt or invoice of an already recorded purchase joins its bill.
  defp api_bill(%{tenant: tenant, payload: payload, vendor: vendor, proof: proof} = ctx) do
    case {ExtractedBill.matches(tenant.id, vendor, payload), proof} do
      {[], _proof} ->
        create_api_bill(ctx)

      {[bill], "receipt"} ->
        {:ok, %{document_id: bill.id, merged: true}}

      {[bill], "invoice"} ->
        if ExtractedBill.bill_proof(bill) == "receipt",
          do: upgrade_bill_proof(tenant, bill, ctx.actor, ctx.command_key, ctx.provenance),
          else: {:error, :probable_duplicate}

      _ambiguous ->
        {:error, :probable_duplicate}
    end
  end

  defp create_api_bill(ctx) do
    %{tenant: tenant, task: task, payload: payload, vendor: vendor} = ctx

    with {:ok, account_id} <- ExtractedBill.expense_account(tenant.id, vendor, ctx.upload),
         payload =
           payload
           |> Map.update!("lines", &put_charge_account(&1, account_id))
           |> put_metadata("vat_allocation", ExtractedBill.vat_allocation(tenant.id, vendor)),
         {:ok, %{document_id: document_id}} <-
           create_direct(
             tenant,
             task,
             :vendor_bill,
             payload,
             ctx.actor,
             ctx.command_key,
             ctx.provenance
           ) do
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

    with %{"state" => %{"document_kind" => kind, "document_id" => doc_id}} = completion <-
           Map.get(metadata || %{}, @completion_key),
         true <- valid_completion_envelope?(completion),
         true <- approval["api_client_id"] == actor.api_client_id,
         true <- kind in ["vendor_bill", "expense"],
         true <- completed_record?(task.tenant_id, completion_kind_atom(kind), doc_id) do
      {:ok,
       %{
         document_id: doc_id,
         record_type: kind,
         merged: approval["merged"] == true
       }}
    else
      _other -> :none
    end
  end

  defp api_completion(_task, _actor), do: :none

  defp completion_kind_atom("vendor_bill"), do: :vendor_bill
  defp completion_kind_atom("expense"), do: :expense
  defp completion_kind_atom("quote"), do: :quote
  defp completion_kind_atom(_other), do: nil

  defp validate_api_actor(%Actor{user: nil} = actor, tenant_id) do
    if is_binary(actor.api_client_id) and Actor.tenant_id(actor) == tenant_id,
      do: :ok,
      else: {:error, :document_approval_actor_unauthorized}
  end

  defp validate_api_actor(_actor, _tenant_id), do: {:error, :document_approval_actor_unauthorized}

  # The automation has no key: the company's switch, read under lock, is its authority.
  defp reconstruct_api_actor(tenant_id, %Actor{api_client_id: "automation:qonto"}) do
    tenant = Tenant |> where([row], row.id == ^tenant_id) |> lock("FOR SHARE") |> Repo.one()

    if tenant && QontoAutomation.since(tenant, "approve_documents"),
      do: {:ok, tenant, Actor.for_automation(tenant)},
      else: {:error, :document_approval_actor_unauthorized}
  end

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
         scopes:
           Enum.uniq(
             (client.scopes || []) ++
               ["finance:read", "finance:write", "banking:read", "banking:write"]
           ),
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
    |> maybe_default_direct_currency(tenant, kind)
    |> Map.put("source_system", "ui")
    |> Map.put("source_id", "document-review:#{task.id}:#{kind}")
    |> ConnectionDefaults.put_api_connection_id(tenant)
  end

  defp maybe_default_direct_currency(payload, tenant, :vendor_bill) do
    if presence(payload["currency"]) do
      payload
    else
      Map.put(payload, "currency", presence(Map.get(tenant, :functional_currency)) || "EUR")
    end
  end

  defp maybe_default_direct_currency(payload, _tenant, _kind), do: payload

  # The UI surface rewrites source_id, so a retry finds its record through the completion state.
  defp direct_target(tenant, task, kind, payload, actor, command_key) do
    if task.status in [:open, :in_progress] do
      create_direct(tenant, task, kind, payload, actor, command_key)
    else
      verify_direct_completion_target(tenant.id, task, kind, command_key)
    end
  end

  defp verify_direct_completion_target(tenant_id, task, kind, command_key) do
    expected_digest = CanonicalJSON.sha256(%{"command_key" => command_key})

    with %{"state" => %{"document_kind" => doc_kind, "document_id" => doc_id} = state} = env <-
           Map.get(task.metadata || %{}, @completion_key),
         true <- valid_completion_envelope?(env),
         true <- doc_kind == Atom.to_string(kind),
         true <- state["command_key_digest"] == expected_digest,
         true <- completed_record?(tenant_id, kind, doc_id) do
      {:ok, %{document_id: doc_id}}
    else
      _other -> {:error, :document_approval_target_changed}
    end
  end

  defp completed_record?(tenant_id, kind, document_id)
       when kind in [:vendor_bill, :quote, :expense] and is_binary(document_id) do
    resource =
      case kind do
        :vendor_bill -> VendorBill
        :expense -> Expense
        :quote -> Quote
      end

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
      workflow_payload = vendor_bill_workflow_payload(payload, lines, vendor.id)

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

  defp vendor_bill_workflow_payload(payload, lines, vendor_id) do
    bill_date = presence(payload["bill_date"])

    payload
    |> Map.take(
      ~w(source_system source_id connection_id document_number currency total_amount metadata)
    )
    |> Map.merge(%{
      "bill_id" => payload["source_id"],
      "vendor_id" => vendor_id,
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

    with {:ok, version} <- target_head_for_completion(tenant_id, kind, document_id),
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
      {:error, _reason} = error -> error
    end
  end

  defp target_head_for_completion(tenant_id, :expense, document_id) do
    case lock_target_head(tenant_id, document_id) do
      %CanonicalVersion{} = version -> {:ok, version}
      nil -> {:ok, nil}
    end
  end

  defp target_head_for_completion(tenant_id, _kind, document_id) do
    case lock_target_head(tenant_id, document_id) do
      %CanonicalVersion{} = version -> {:ok, version}
      nil -> {:error, :document_approval_target_changed}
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
      "document_version_id" => version && version.id,
      "mutation_id" => version && version.mutation_id,
      "canonical_content_hash" => version && version.canonical_content_hash,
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
    |> maybe_run_vat_switch()
  end

  defp maybe_run_vat_switch({:ok, {:vat_switch, ctx}}), do: execute_vat_switch(ctx)
  defp maybe_run_vat_switch(other), do: other

  # Orchestrated outside any wrapping transaction so 44566 creation, unpost, bill posting,
  # and bill payment each own their transaction and Ash notifications. Serialized per bank
  # transaction so concurrent retries or competing documents on the same transaction observe
  # the settled state instead of racing on unpost/repost.
  defp execute_vat_switch(ctx) do
    :global.trans({{:qonto_vat_switch, ctx.tenant.id, ctx.txn.id}, self()}, fn ->
      case recheck_vat_switch_state(ctx) do
        {:already_completed, result} ->
          {:ok, result}

        {:proceed, fresh_txn} ->
          run_vat_switch_steps(%{ctx | txn: fresh_txn})

        {:error, _reason} = error ->
          error
      end
    end)
  end

  defp recheck_vat_switch_state(ctx) do
    Repo.transaction(fn ->
      Repo.put_tenant(ctx.tenant.id)
      evaluate_fresh_vat_switch_state(ctx)
    end)
    |> Repo.unwrap_transaction()
  end

  defp evaluate_fresh_vat_switch_state(ctx) do
    case lock_task(ctx.tenant.id, ctx.task.id) do
      %Task{} = task -> check_fresh_task_and_txn(task, ctx)
      nil -> {:error, :document_approval_authority_missing}
    end
  end

  defp check_fresh_task_and_txn(%Task{status: :resolved} = task, ctx) do
    case existing_completion(task, ctx) do
      {:ok, result} -> {:already_completed, result}
      :none -> {:error, :document_approval_task_terminal}
    end
  end

  defp check_fresh_task_and_txn(%Task{status: status}, ctx) do
    if vat_switch_task_open?(status, ctx.surface) do
      recheck_qonto_expense_target(ctx)
    else
      {:error, :document_approval_task_terminal}
    end
  end

  defp vat_switch_task_open?(status, :api), do: status in [:open, :in_progress, :snoozed]
  defp vat_switch_task_open?(status, _surface), do: status in [:open, :in_progress]

  defp recheck_qonto_expense_target(ctx) do
    total = ctx.payload["total_amount"] || ctx.payload["amount"]

    currency =
      presence(ctx.payload["currency"]) || Map.get(ctx.tenant, :functional_currency) || "EUR"

    expected_txn_id = ctx.txn.id

    case QontoMatch.resolve(ctx.tenant.id, ctx.upload, total, currency, lock?: true) do
      {:ok, {:posted_expense, %{id: ^expected_txn_id} = fresh_txn, _expense}} ->
        {:proceed, fresh_txn}

      _other ->
        {:error, :document_approval_target_changed}
    end
  end

  defp existing_completion(task, %{surface: :api, actor: actor}), do: api_completion(task, actor)

  defp existing_completion(task, %{actor: actor, verified: verified}),
    do: ui_completion(task, actor, verified)

  defp run_vat_switch_steps(%{tenant: tenant, actor: actor, txn: txn} = ctx) do
    with {:ok, payload} <- prepare_vat_switch_payload(ctx),
         :ok <- preflight_vat_switch(tenant, actor, txn, payload),
         {:ok, %{bank_transaction: unposted_txn}} <-
           BankTransactionMutationService.unpost(txn, tenant,
             actor: actor,
             surface: ctx.surface,
             executor_id: "Backfill.Inbox.DocumentApproval/qonto_vat_switch/unpost"
           ),
         {:ok, bill} <- create_vat_switch_bill(ctx, payload),
         {:ok, posted_bill} <-
           VendorBillAutoPost.ensure_posted(bill, tenant,
             actor: actor,
             surface: ctx.surface,
             idempotency_key: "#{ctx.command_key}:vat-switch-post",
             executor_id: "Backfill.Inbox.DocumentApproval/qonto_vat_switch/post"
           ),
         {:ok, _applied} <-
           BankTransactionMutationService.apply_to_vendor_bill(
             unposted_txn,
             posted_bill.id,
             Decimal.abs(unposted_txn.amount),
             tenant,
             actor: actor,
             surface: ctx.surface,
             categorization: vat_switch_categorization(tenant.id, posted_bill),
             executor_id: "Backfill.Inbox.DocumentApproval/qonto_vat_switch/apply"
           ),
         :ok <- resolve_vat_switch_task(ctx, posted_bill.id) do
      {:ok,
       %{
         document_id: posted_bill.id,
         record_type: "vendor_bill",
         merged: false,
         qonto_action: :vat_switched
       }}
    end
  end

  defp vat_switch_categorization(tenant_id, %VendorBill{} = bill) do
    case QontoMatch.resolve_vendor_uuid(tenant_id, bill.vendor_id,
           source_system: bill.source_system,
           connection_id: bill.connection_id
         ) do
      uuid when is_binary(uuid) -> %{"transaction_type" => "bill_payment", "vendor_id" => uuid}
      nil -> %{"transaction_type" => "bill_payment"}
    end
  end

  defp prepare_vat_switch_payload(%{
         surface: :api,
         tenant: tenant,
         vendor: vendor,
         upload: upload,
         payload: payload
       }) do
    Repo.with_tenant(tenant.id, fn ->
      # The posted expense already has its account, maybe chosen by a person: its bill keeps it.
      with {:ok, account_id} <- replaced_expense_account(tenant.id, vendor, upload) do
        {:ok, Map.update!(payload, "lines", &put_charge_account(&1, account_id))}
      end
    end)
  end

  defp prepare_vat_switch_payload(%{payload: payload}), do: {:ok, payload}

  defp replaced_expense_account(tenant_id, vendor, upload) do
    case ExtractedBill.transaction_account(tenant_id, upload) do
      nil -> ExtractedBill.expense_account(tenant_id, vendor, upload)
      account_id -> {:ok, account_id}
    end
  end

  defp preflight_vat_switch(tenant, actor, txn, payload) do
    lines = Map.get(payload, "lines", [])
    opts = vat_switch_preflight_opts(payload)

    with :ok <- VendorBillAutoPost.authorize_actor(actor, tenant.id),
         :ok <- verify_unpostable_txn(tenant.id, txn),
         :ok <- VendorBillAutoPost.check_period_open(tenant, txn.posted_at),
         {:ok, _conn_id} <- ConnectionDefaults.api_connection_id(tenant),
         :ok <- verify_vat_switch_bill_inputs(tenant.id, payload, lines) do
      VendorBillAutoPost.preflight_for_new_bill(
        tenant,
        lines,
        payload["tax_amount"],
        payload["currency"],
        opts
      )
    end
  end

  defp vat_switch_preflight_opts(payload) do
    [
      total_amount: payload["total_amount"],
      vat_allocation: get_in(payload, ["metadata", "vat_allocation"]),
      bill_date: payload["document_date"] || payload["bill_date"] || payload["effective_date"]
    ]
  end

  defp verify_unpostable_txn(tenant_id, txn) do
    attempt_id = get_in(txn.metadata || %{}, ["bank_mutation_attempt_id"])

    if txn.status == :posted and is_binary(attempt_id) do
      VendorBillAutoPost.check_bank_account_ready(tenant_id, txn)
    else
      {:error, :bank_posting_attempt_missing}
    end
  end

  defp verify_vat_switch_bill_inputs(tenant_id, payload, lines) do
    Repo.with_tenant(tenant_id, fn ->
      with true <- valid_lines?(lines) || {:error, :document_approval_vendor_bill_lines_required},
           {:ok, _accounts} <-
             authorize_accounts(
               tenant_id,
               lines |> Enum.reject(&tax_line?/1) |> Enum.map(& &1["account_id"])
             ),
           {:ok, party, _read} <-
             authorize_party(tenant_id, Vendor, payload["vendor_id"], payload["vendor_name"]),
           true <-
             (not is_nil(party) or presence(payload["vendor_name"]) != nil) ||
               {:error, :document_approval_party_required} do
        validate_vat_switch_bill_payload(payload, lines, party)
      end
    end)
  end

  defp validate_vat_switch_bill_payload(payload, lines, party) do
    vendor_id = if party, do: party.id, else: "preflight-vendor"
    workflow_payload = vendor_bill_workflow_payload(payload, lines, vendor_id)

    with {:ok, validated} <- VendorBillPayload.validate(workflow_payload),
         :ok <- require_bill_date(validated.bill_date) do
      validate_decimal_fields(validated)
    end
  end

  defp require_bill_date(%Date{}), do: :ok

  defp require_bill_date(_missing),
    do: {:error, {:invalid_payload, %{bill_date: ["can't be blank"]}}}

  defp validate_decimal_fields(validated) do
    invalid =
      [
        total_amount: validated.total_amount,
        subtotal: validated.subtotal,
        tax_amount: validated.tax_amount
      ]
      |> Enum.reject(fn {_field, value} -> is_nil(value) or valid_decimal?(value) end)
      |> Map.new(fn {field, _value} -> {field, ["is invalid"]} end)

    if invalid == %{}, do: :ok, else: {:error, {:invalid_payload, invalid}}
  end

  defp valid_decimal?(value), do: match?({:ok, _dec}, Decimal.cast(value))

  defp create_vat_switch_bill(ctx, payload) do
    Repo.transaction(fn ->
      Repo.put_tenant(ctx.tenant.id)

      with %Task{} = task <- lock_task(ctx.tenant.id, ctx.task.id),
           %Upload{} = upload <- lock_upload(ctx.tenant.id, ctx.upload.id),
           {:ok, %{document_id: bill_id} = result} <-
             create_direct(
               ctx.tenant,
               task,
               :vendor_bill,
               payload,
               ctx.actor,
               ctx.command_key,
               ctx.provenance
             ),
           :ok <-
             attach_source_file(
               ctx.tenant.id,
               :vendor_bill,
               upload,
               ctx.blob,
               result,
               ctx.actor
             ),
           {:ok, bill} <-
             Procurement.get_canonical_vendor_bill(bill_id,
               tenant: ctx.tenant.id,
               authorize?: false
             ) do
        {:ok, bill}
      else
        nil -> Repo.rollback(:document_approval_authority_missing)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
  end

  defp resolve_vat_switch_task(ctx, bill_id) do
    Repo.transaction(fn ->
      Repo.put_tenant(ctx.tenant.id)

      with %Task{} = task <- lock_task(ctx.tenant.id, ctx.task.id),
           {:ok, _resolved} <-
             resolve_direct_task(
               task,
               :vendor_bill,
               %{document_id: bill_id},
               ctx.actor,
               ctx.tenant.id,
               ctx.command_key,
               ctx.extra
             ) do
        :ok
      else
        nil -> Repo.rollback(:document_approval_authority_missing)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
  end

  defp normalize_for_vat_switch_bill(payload, :vendor_bill), do: payload

  defp normalize_for_vat_switch_bill(payload, :expense) do
    default_account = payload["expense_account_id"]
    total = payload["total_amount"] || payload["amount"]
    lines = Enum.map(payload["lines"] || [], &normalize_vat_switch_line(&1, default_account))

    %{
      "vendor_id" => payload["vendor_id"],
      "vendor_name" => payload["vendor_name"] || payload["description"],
      "currency" => payload["currency"],
      "total_amount" => total,
      "subtotal" => vat_switch_subtotal(total, payload["tax_amount"], payload["subtotal"]),
      "tax_amount" => payload["tax_amount"],
      "bill_date" => payload["bill_date"] || payload["expense_date"],
      "due_date" => payload["due_date"] || payload["expense_date"],
      "metadata" => Map.put(payload["metadata"] || %{}, "vat_allocation", "shared"),
      "lines" => lines
    }
  end

  defp normalize_vat_switch_line(line, default_account) do
    if tax_line?(line) do
      line
    else
      account_id = line["account_id"] || line["expense_account_id"] || default_account
      line |> Map.delete("expense_account_id") |> Map.put("account_id", account_id)
    end
  end

  defp vat_switch_subtotal(total, tax_amount, fallback) do
    case {Decimal.cast(total), Decimal.cast(tax_amount)} do
      {{:ok, total_dec}, {:ok, tax_dec}} -> Decimal.sub(total_dec, tax_dec) |> Decimal.to_string()
      _other -> fallback || total
    end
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
