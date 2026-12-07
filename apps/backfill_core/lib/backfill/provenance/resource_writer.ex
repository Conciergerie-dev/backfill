# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceWriter do
  @moduledoc """
  Resource-neutral atomic writer for canonical mutation occurrences.

  A group is claimed independently and may contain many deterministic item
  ordinals. Each item claim, document transition, version occurrence, normalized
  lines, immutable mutation, and policy job share one database transaction.
  Group finalization is explicit; single-command surfaces may request immediate
  finalization through the workflow option.
  """

  import Ecto.Query

  alias Backfill.Documents.Hash
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.LedgerCI.CanonicalJSON

  alias Backfill.Provenance.{
    Digest,
    GlMutationRegistry,
    MutationContext,
    MutationEnvelope,
    ResourceAtomicCompanion
  }

  alias Backfill.Provenance.MutationEventContext
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}

  @type result :: %{
          document: struct(),
          version: CanonicalVersion.t(),
          mutation_group: LedgerMutationGroup.t(),
          mutation: CanonicalMutation.t(),
          outcome: :version_created | :no_op,
          payload_hash: String.t()
        }

  @doc """
  Creates a resource document from an authenticated adapter callback.

  This low-level primitive is intentionally owned by the shared writer. Adapter
  callers may prepare hook context on the changeset, but ingress code must enter
  through a registered workflow and a claimed mutation event.
  """
  @spec create_adapter_document(module(), atom(), map(), keyword(), (Ash.Changeset.t() ->
                                                                       Ash.Changeset.t())) ::
          {:ok, struct(), [Ash.Notifier.Notification.t()]} | {:error, term()}
  def create_adapter_document(resource, action, attrs, ash_opts, prepare_changeset)
      when is_atom(resource) and is_atom(action) and is_function(prepare_changeset, 1) do
    changeset =
      resource
      |> Ash.Changeset.for_create(action, attrs, ash_opts)
      |> prepare_changeset.()

    Ash.create(changeset, Keyword.put(ash_opts, :return_notifications?, true))
  end

  @doc "Persists one trusted registered-resource event or returns its original effect."
  @spec persist(
          module(),
          map(),
          term(),
          map(),
          MutationContext.t(),
          MutationEventContext.t(),
          keyword()
        ) :: {:ok, result()} | {:error, term()}
  def persist(
        spec,
        tenant,
        canonical,
        payload_map,
        %MutationContext{} = context,
        %MutationEventContext{} = event,
        opts \\ []
      ) do
    actor = Keyword.get(opts, :actor)

    with :ok <- MutationContext.validate_write(context),
         true <- GlMutationRegistry.registered_spec?(spec),
         :ok <- validate_tenant(tenant.id, context.tenant_id),
         :ok <- MutationContext.validate_actor(context, actor),
         :ok <- validate_event_scope(spec, context, event),
         :ok <- validate_atomic_companion(context, opts) do
      codec = spec.codec()
      adapter = spec.adapter()
      payload_map = codec.normalize_payload(payload_map)

      opts =
        opts
        |> Keyword.put(:accepted_at, event.accepted_at)
        |> Keyword.put(:mutation_context, context)
        |> Keyword.put(:mutation_event, event)

      claim = %{
        spec: spec,
        codec: codec,
        adapter: adapter,
        document_type: spec.document_type(),
        tenant: tenant,
        canonical: adapter.normalize_canonical(canonical),
        input_payload: payload_map,
        payload_map: payload_map,
        target_locator: codec.target_locator!(payload_map),
        event: event,
        opts: opts
      }

      with :ok <- validate_source_evidence_binding(spec, context, event, actor, claim) do
        persist_validated_claim(context, claim)
      end
    else
      false -> {:error, :provenance_resource_not_registered}
      {:error, _reason} = error -> error
    end
  rescue
    error in ArgumentError -> {:error, {:invalid_provenance, Exception.message(error)}}
  end

  defp persist_validated_claim(context, claim) do
    Repo.transaction(fn -> persist_transaction(context, claim) end)
    |> case do
      {:ok, {:ok, result}} -> {:ok, notify_or_defer(result)}
      {:ok, {:rejected, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp validate_source_evidence_binding(
         spec,
         context,
         event,
         actor,
         %{target_locator: target_locator, opts: opts}
       ) do
    case Keyword.get(opts, :source_evidence) do
      %{"kind" => "document_review_approval"} = evidence ->
        binding = %{
          tenant_id: context.tenant_id,
          group_kind: context.group_kind,
          actor_id: context.actor_id,
          actor_tenant_id: actor && Backfill.Actor.tenant_id(actor),
          actor_tenant_user_id: actor && Backfill.Actor.tenant_user_id(actor),
          actor_role: actor && actor.role,
          actor_membership_status: actor && actor.tenant_user.invite_status,
          idempotency_scope: context.idempotency_scope,
          idempotency_key_digest:
            CanonicalJSON.sha256(%{"command_key" => context.idempotency_key}),
          correlation_id: context.correlation_id,
          executor_kind: context.executor_kind,
          executor_id: context.executor_id,
          document_type: spec.document_type(),
          event_scope: event.event_idempotency_scope,
          event_key: event.event_idempotency_key,
          group_ordinal: event.group_ordinal,
          expected_base_version_id: event.expected_base_version_id,
          expected_base_content_hash: event.expected_base_content_hash,
          command_action: Keyword.get(opts, :command_action),
          semantic_action: Keyword.get(opts, :semantic_action),
          source_evidence_input: Keyword.get(opts, :source_evidence_input),
          source_evidence_request_identity: Keyword.get(opts, :source_evidence_request_identity),
          target_locator: target_locator
        }

        if DocumentApproval.valid_writer_binding?(evidence, binding),
          do: :ok,
          else: {:error, :document_approval_writer_binding_mismatch}

      _other_source_evidence ->
        :ok
    end
  end

  @doc "Runs a legacy type transition and its document write together on the same connection."
  def with_transition_transaction(opts, operation) do
    workflow_opts =
      Keyword.merge(opts, quarantine?: false, reactor_async?: false, workflow_tracking?: false)

    transaction_opts = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    Repo.transaction(
      fn ->
        case operation.(workflow_opts) do
          {:ok, value} -> value
          {:error, reason} -> Repo.rollback(reason)
        end
      end,
      transaction_opts
    )
    |> notify_deferred_result()
  end

  @doc "Delivers deferred Ash notifications after the outer command transaction returns."
  def notify_deferred_result({:ok, %{deferred_notifications: notifications} = result}) do
    case Ash.Notifier.notify(notifications) do
      [] -> {:ok, Map.delete(result, :deferred_notifications)}
      deferred -> {:error, {:deferred_notifications, deferred}}
    end
  end

  def notify_deferred_result(result), do: result

  defp notify_or_defer(result) do
    deferred_notifications =
      result
      |> Map.get(:notifications, [])
      |> Ash.Notifier.notify()

    result = Map.delete(result, :notifications)

    case deferred_notifications do
      [] -> result
      notifications -> Map.put(result, :deferred_notifications, notifications)
    end
  end

  @doc "Begins a group whose ingress host will dispatch and finalize multiple events."
  @spec begin_group(MutationContext.t()) ::
          {:ok, LedgerMutationGroup.t()} | {:error, term()}
  def begin_group(%MutationContext{} = context) do
    Repo.transaction(fn ->
      case MutationContext.validate_write(context) do
        :ok -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end

      Repo.put_tenant(to_string(context.tenant_id))

      case claim_group(context) do
        {:ok, %{correlation_id: correlation_id} = group}
        when correlation_id == context.correlation_id ->
          group

        {:ok, _changed_intent} ->
          # Correlation carries grouped-command intent. Authenticate it while
          # holding the same advisory lock as the v1 request digest so a
          # concurrent command cannot pass a separate check before insertion.
          Repo.rollback(:group_idempotency_conflict)

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  @doc "Finalizes an open group after its initiating operation has appended all events."
  @spec finalize_group(MutationContext.t(), :committed | :partial | :failed) ::
          {:ok, LedgerMutationGroup.t()} | {:error, term()}
  def finalize_group(%MutationContext{} = context, status)
      when status in [:committed, :partial, :failed] do
    Repo.transaction(fn ->
      case MutationContext.validate_write(context) do
        :ok -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end

      Repo.put_tenant(to_string(context.tenant_id))

      case claim_group(context, :require_existing) do
        {:ok, group} -> finalize_group_record(group, status)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {:ok, group}} -> {:ok, group}
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Builds the stable advisory-lock namespace for one registered resource."
  @spec target_lock_namespace(module(), Ecto.UUID.t()) :: String.t()
  def target_lock_namespace(spec, tenant_id) do
    # The finance prefix is frozen for rolling-deploy compatibility with the
    # original advisory-lock namespace. Changing it would partition old and new locks.
    "finance-#{spec.event_scope()}-target:#{tenant_id}"
  end

  defp validate_tenant(tenant_id, tenant_id), do: :ok
  defp validate_tenant(_tenant_id, _context_tenant_id), do: {:error, :tenant_mismatch}

  defp validate_event_scope(spec, context, event) do
    if event.event_idempotency_scope == "#{context.idempotency_scope}:#{spec.event_scope()}" do
      :ok
    else
      {:error, :mutation_event_scope_mismatch}
    end
  end

  defp persist_transaction(context, claim) do
    Repo.put_tenant(to_string(context.tenant_id))

    legacy_identity = legacy_event_identity(context, claim)

    # Required transaction-lock order:
    # legacy event claim -> hook selection -> mutation group -> target locator -> document head.
    Repo.advisory_xact_lock(
      "provenance-legacy-event-claim:v1:#{context.tenant_id}",
      legacy_identity.event_claim_digest
    )

    case find_legacy_version(context.tenant_id, legacy_identity.event_claim_digest) do
      %CanonicalVersion{} = version ->
        legacy_retry(claim, version, legacy_identity)

      nil ->
        persist_new_or_legacy_event(context, claim, legacy_identity)
    end
  end

  defp persist_new_or_legacy_event(context, claim, _legacy_identity) do
    case claim_group(context) do
      {:ok, group} ->
        claim
        |> Map.merge(%{context: context, group: group})
        |> claim_event()
        |> settle_event(group, claim.opts)

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp legacy_retry(claim, version, legacy_identity) do
    if version.legacy_intent_digest == legacy_identity.intent_digest do
      document = claim.adapter.get_document(claim.tenant.id, version.document_id)

      if is_nil(document) do
        Repo.rollback(:legacy_unsupported_document_missing)
      else
        {:ok,
         %{
           document: document,
           version: version,
           payload_hash: version.payload_hash,
           legacy_unsupported?: true,
           provenance_coverage_reason: version.provenance_coverage_reason,
           notifications: []
         }}
      end
    else
      Repo.rollback(:event_idempotency_conflict)
    end
  end

  defp find_legacy_version(tenant_id, event_claim_digest) do
    CanonicalVersion
    |> where(
      [version],
      version.tenant_id == ^tenant_id and
        version.legacy_event_claim_digest == ^event_claim_digest
    )
    |> Repo.one()
  end

  defp legacy_event_identity(context, claim) do
    group_attrs = MutationContext.to_group_attributes(context)

    {group_scope, group_key_hash} =
      Digest.idempotency(context.idempotency_scope, context.idempotency_key)

    {event_scope, event_key_hash} =
      Digest.idempotency(
        claim.event.event_idempotency_scope,
        claim.event.event_idempotency_key
      )

    event_claim = %{
      "event_key_hash" => event_key_hash,
      "event_scope" => event_scope,
      "group_key_hash" => group_key_hash,
      "group_scope" => group_scope,
      "resource" => Atom.to_string(claim.spec.resource_id())
    }

    intent = %{
      "command_action" => Keyword.get(claim.opts, :command_action),
      "event_claim" => event_claim,
      "expected_base_content_hash" => claim.event.expected_base_content_hash,
      "expected_base_version_id" => claim.event.expected_base_version_id,
      "group_ordinal" => claim.event.group_ordinal,
      "group_request_digest" => group_attrs.request_digest,
      "input_payload" => claim.input_payload,
      "semantic_action" => Keyword.get(claim.opts, :semantic_action),
      "target_locator" => claim.target_locator
    }

    %{
      event_claim_digest:
        Digest.component(
          "after-save-legacy-event-claim",
          event_claim,
          Digest.max_component_bytes()
        ),
      intent_digest:
        Digest.component(
          "after-save-legacy-intent",
          intent,
          Digest.max_component_bytes()
        )
    }
  end

  defp settle_event({:ok, effect}, _group, opts) do
    case maybe_finalize_effect(effect, opts) do
      {:ok, finalized_effect} -> {:ok, finalized_effect}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp settle_event({:rejected, reason, mutation}, group, opts) do
    case maybe_finalize_rejection(group, opts) do
      {:ok, _group} -> {:rejected, rejection_error(reason, mutation)}
      {:error, finalize_reason} -> Repo.rollback(finalize_reason)
    end
  end

  defp settle_event({:error, reason}, _group, _opts), do: Repo.rollback(reason)

  defp claim_group(context, missing_group \\ :insert) do
    attrs = MutationContext.to_group_attributes(context)

    Repo.advisory_xact_lock(
      "ledger-mutation-group:#{context.tenant_id}",
      "#{attrs.idempotency_scope}:#{attrs.idempotency_key_hash}"
    )

    case find_group(context.tenant_id, attrs.idempotency_scope, attrs.idempotency_key_hash) do
      nil when missing_group == :insert ->
        now = DateTime.utc_now()

        attrs
        |> Map.merge(%{status: :open, inserted_at: now, updated_at: now})
        |> then(&struct(LedgerMutationGroup, &1))
        |> Repo.insert()

      nil ->
        {:error, :mutation_group_not_found}

      %LedgerMutationGroup{request_digest: request_digest} = group ->
        if request_digest == attrs.request_digest do
          {:ok, group}
        else
          {:error, :group_idempotency_conflict}
        end
    end
  end

  defp find_group(tenant_id, scope, key_hash) do
    LedgerMutationGroup
    |> where(
      [group],
      group.tenant_id == ^tenant_id and group.idempotency_scope == ^scope and
        group.idempotency_key_hash == ^key_hash
    )
    |> Repo.one()
  end

  defp claim_event(%{tenant: tenant, group: group, event: event} = claim) do
    {event_scope, event_key_hash} =
      Digest.idempotency(event.event_idempotency_scope, event.event_idempotency_key)

    claim = Map.merge(claim, %{event_scope: event_scope, event_key_hash: event_key_hash})

    case find_mutation(group.id, tenant.id, event_scope, event_key_hash) do
      %CanonicalMutation{} = mutation ->
        existing_effect(claim, mutation)

      nil ->
        with :ok <- require_open_group(group),
             :ok <- require_next_ordinal(group, tenant.id, event.group_ordinal),
             :ok <- authenticate_causal_links(tenant.id, event),
             {:ok, companion_state} <- prepare_atomic_companion(claim.context, claim) do
          claim
          |> persist_new_event()
          |> complete_new_event_companion(claim, companion_state)
        end
    end
  end

  defp find_mutation(group_id, tenant_id, scope, key_hash) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group_id and
        mutation.event_idempotency_scope == ^scope and
        mutation.event_idempotency_key_hash == ^key_hash
    )
    |> Repo.one()
  end

  defp require_open_group(%{status: :open}), do: :ok
  defp require_open_group(_group), do: {:error, :mutation_group_finalized}

  defp require_next_ordinal(group, tenant_id, ordinal) do
    next_ordinal =
      CanonicalMutation
      |> where(
        [mutation],
        mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group.id
      )
      |> select([mutation], fragment("COALESCE(MAX(?), 0)", mutation.group_ordinal))
      |> Repo.one()
      |> Kernel.+(1)

    if ordinal == next_ordinal, do: :ok, else: {:error, {:group_ordinal_conflict, next_ordinal}}
  end

  defp authenticate_causal_links(tenant_id, event) do
    [event.causation_mutation_id, event.root_mutation_id]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.reduce_while(:ok, fn mutation_id, :ok ->
      case Repo.get(CanonicalMutation, mutation_id) do
        %CanonicalMutation{tenant_id: ^tenant_id} -> {:cont, :ok}
        _other -> {:halt, {:error, :invalid_causal_mutation}}
      end
    end)
  end

  defp existing_effect(%{event: event, codec: codec} = claim, mutation) do
    with {:ok, base} <- authenticate_base(claim, mutation.document_id, event),
         command <-
           codec.retry_command!(
             mutation.command_codec_version,
             mutation.command,
             claim.input_payload
           ),
         candidate <-
           mutation_attrs(
             %{
               claim
               | event_scope: mutation.event_idempotency_scope,
                 event_key_hash: mutation.event_idempotency_key_hash
             }
             |> Map.put(:command, command)
             |> Map.put(:codec_version, mutation.command_codec_version)
             |> Map.put(:document_id, mutation.document_id),
             base,
             %{
               id: mutation.id,
               schema_version: mutation.schema_version,
               document_sequence: mutation.document_sequence,
               operation: claim.adapter.operation(command, base),
               outcome: mutation.outcome,
               result_version_id: mutation.result_version_id,
               result_content_hash: mutation.result_content_hash,
               reason_code: mutation.reason_code,
               component_digest_codec_version: mutation.component_digest_codec_version,
               intent_digest_codec_version: mutation.intent_digest_codec_version,
               mutation_digest_codec_version: mutation.mutation_digest_codec_version
             }
           ),
         :ok <- compare_existing_intent(mutation, candidate) do
      existing_result(claim, mutation)
    end
  end

  defp existing_result(_claim, %CanonicalMutation{outcome: :rejected} = mutation),
    do: {:rejected, mutation.reason_code, mutation}

  defp existing_result(claim, mutation) do
    version_id = mutation.result_version_id || mutation.expected_base_version_id
    version = Repo.get!(CanonicalVersion, version_id)
    document = claim.adapter.get_document(claim.tenant.id, mutation.document_id)
    group = Repo.get!(LedgerMutationGroup, mutation.mutation_group_id)

    if is_nil(document) do
      {:error, :mutation_document_missing}
    else
      {:ok, result(document, version, group, mutation)}
    end
  end

  defp compare_existing_intent(mutation, candidate) do
    if mutation.intent_digest == candidate.intent_digest do
      :ok
    else
      {:error, :event_idempotency_conflict}
    end
  end

  defp persist_new_event(
         %{
           tenant: tenant,
           target_locator: target_locator,
           event: event,
           spec: spec,
           adapter: adapter
         } = claim
       ) do
    locator_digest = Digest.component("target-locator", target_locator, 8_192)

    Repo.advisory_xact_lock(target_lock_namespace(spec, tenant.id), locator_digest)

    document = adapter.locate_document(tenant.id, target_locator)

    dependency_opts =
      Keyword.merge(claim.opts,
        provenance_document_exists?: not is_nil(document),
        provenance_payload: claim.payload_map,
        provenance_target_locator: target_locator
      )

    case adapter.prepare_dependencies(tenant, dependency_opts) do
      {:ok, dependency_context} ->
        persist_after_dependencies(claim, document, event, dependency_context)

      {:legacy_unsupported, _reason} ->
        {:error, :after_save_hook_legacy_disposition_required}

      {:error, _reason} = error ->
        error
    end
  end

  defp persist_after_dependencies(claim, document, event, dependency_context) do
    claim =
      claim
      |> Map.put(:dependency_context, dependency_context)
      |> Map.update!(:opts, fn opts ->
        Keyword.put(opts, :authenticated_dependency_context, dependency_context)
      end)

    cond do
      is_nil(document) and not is_nil(event.expected_base_version_id) ->
        {:error, :expected_base_target_missing}

      not is_nil(document) and is_nil(event.expected_base_version_id) ->
        {:error, :expected_base_required}

      is_nil(document) ->
        persist_created_document(claim)

      true ->
        claim |> Map.put(:document, document) |> persist_existing_document()
    end
  end

  defp persist_existing_document(%{tenant: tenant, document: document, event: event} = claim) do
    Repo.document_version_xact_lock(tenant.id, document.id)

    with {:ok, base} <- authenticate_base(claim, document.id, event),
         head <- latest_version(tenant.id, document.id),
         :ok <- validate_head_document_type(claim, head) do
      claim =
        claim
        |> Map.put(:base, base)
        |> Map.put(:head, head)

      if head_matches_base?(claim, head, base) do
        persist_against_head(claim)
      else
        dependencies =
          claim.adapter.rejected_dependencies(
            claim.dependency_context,
            "stale_expected_base"
          )

        claim
        |> Map.put(:runtime_dependencies, dependencies)
        |> Map.put(:codec_version, command_codec_version(claim, dependencies))
        |> Map.put(
          :command,
          claim.codec.build!(claim.payload_map, base.payload,
            input_payload: claim.input_payload,
            semantic_action: Keyword.get(claim.opts, :semantic_action),
            runtime_dependencies: dependencies,
            source_evidence: Keyword.get(claim.opts, :source_evidence),
            atomic_companion_evidence: Keyword.get(claim.opts, :atomic_companion_evidence)
          )
        )
        |> persist_rejected("stale_expected_base")
      end
    end
  end

  defp validate_head_document_type(%{document_type: document_type}, %{
         document_type: document_type
       }),
       do: :ok

  defp validate_head_document_type(%{spec: spec, document_type: canonical}, %{
         document_type: legacy
       }) do
    resource_id = spec.resource_id()

    case GlMutationRegistry.fetch_document_type_transition(legacy) do
      {:ok, %{resource_id: ^resource_id, to_document_type: ^canonical}} ->
        {:error, {:resource_document_type_transition_required, legacy, canonical}}

      _invalid_or_unowned_type ->
        {:error, :resource_head_document_type_invalid}
    end
  end

  defp validate_head_document_type(_claim, nil), do: {:error, :resource_head_missing}

  defp head_matches_base?(%{codec: codec}, head, base) do
    head && head.id == base.id &&
      codec.content_hash(head) == codec.content_hash(base)
  end

  defp persist_created_document(%{tenant: tenant, adapter: adapter} = claim) do
    with {:ok, document, notifications} <-
           adapter.create_document(
             tenant,
             claim.canonical,
             claim.payload_map,
             claim.opts
           ),
         {:ok, claim} <- effective_claim(claim, document, nil, notifications),
         :ok <- Repo.document_version_xact_lock(tenant.id, document.id) do
      case latest_version(tenant.id, document.id) do
        nil ->
          claim
          |> Map.merge(%{document: document, head: nil, base: nil})
          |> persist_version_created()

        _head ->
          {:error, :create_target_already_versioned}
      end
    end
  end

  defp persist_against_head(%{head: head} = claim) do
    Repo.query!("SAVEPOINT provenance_effective_state")

    with {:ok, document, notifications} <- persist_existing_state(claim),
         {:ok, effective} <- effective_claim(claim, document, claim.base, notifications) do
      if claim.codec.content_hash(head) ==
           claim.codec.content_hash(%{
             document_type: claim.document_type,
             payload: effective.payload_map
           }) do
        Repo.query!("ROLLBACK TO SAVEPOINT provenance_effective_state")
        Repo.query!("RELEASE SAVEPOINT provenance_effective_state")

        effective
        |> Map.put(:document, claim.document)
        |> persist_no_op()
      else
        Repo.query!("RELEASE SAVEPOINT provenance_effective_state")
        persist_version_created(effective)
      end
    else
      {:error, reason} ->
        Repo.query!("ROLLBACK TO SAVEPOINT provenance_effective_state")
        Repo.query!("RELEASE SAVEPOINT provenance_effective_state")
        {:error, reason}
    end
  end

  defp effective_claim(claim, document, base, notifications) do
    payload_map =
      claim.input_payload
      |> claim.adapter.effective_payload(document)
      |> claim.codec.normalize_payload()

    with true <- claim.codec.target_locator!(payload_map) == claim.target_locator,
         {:ok, dependencies} <-
           claim.adapter.effective_dependencies(document, claim.dependency_context) do
      {:ok,
       claim
       |> Map.put(:document, document)
       |> Map.put(:notifications, notifications)
       |> Map.put(:payload_map, payload_map)
       |> Map.put(:runtime_dependencies, dependencies)
       |> Map.put(
         :codec_version,
         command_codec_version(claim, dependencies)
       )
       |> Map.put(
         :command,
         claim.codec.build!(payload_map, base && base.payload,
           input_payload: claim.input_payload,
           semantic_action: Keyword.get(claim.opts, :semantic_action),
           runtime_dependencies: dependencies,
           source_evidence: Keyword.get(claim.opts, :source_evidence),
           atomic_companion_evidence: Keyword.get(claim.opts, :atomic_companion_evidence)
         )
       )}
    else
      false -> {:error, :hook_modified_target_locator}
      {:error, _reason} = error -> error
    end
  end

  defp persist_existing_state(%{adapter: adapter, opts: opts} = claim) do
    case Keyword.get(opts, :semantic_action) do
      nil ->
        adapter.update_document(
          claim.tenant,
          claim.document,
          claim.canonical,
          claim.payload_map,
          opts
        )

      action ->
        adapter.semantic_action(
          claim.tenant,
          claim.document,
          action,
          claim.canonical,
          claim.payload_map,
          opts
        )
    end
  end

  defp persist_no_op(%{tenant: tenant, document: document, head: head, group: group} = claim) do
    mutation =
      mutation_attrs(
        Map.put(claim, :document_id, document.id),
        head,
        %{
          document_sequence: next_document_sequence(tenant.id, document.id),
          operation: operation_from_claim(claim),
          outcome: :no_op
        }
      )
      |> insert_mutation!()

    {:ok, result(document, head, group, mutation)}
  end

  defp persist_version_created(
         %{tenant: tenant, document: document, head: head, group: group, adapter: adapter} =
           claim
       ) do
    mutation_id = Ecto.UUID.generate()
    version_id = Ecto.UUID.generate()

    content_hash =
      claim.codec.content_hash(%{
        document_type: claim.document_type,
        payload: claim.payload_map
      })

    document_sequence = next_document_sequence(tenant.id, document.id)

    mutation_attrs =
      mutation_attrs(
        Map.put(claim, :document_id, document.id),
        head,
        %{
          id: mutation_id,
          document_sequence: document_sequence,
          operation: operation_from_claim(claim),
          outcome: :version_created,
          result_version_id: version_id,
          result_content_hash: content_hash
        }
      )

    with {:ok, version} <-
           adapter.persist_version(%{
             tenant: tenant,
             document: document,
             parent: head,
             canonical: claim.canonical,
             payload: claim.payload_map,
             content_hash: content_hash,
             content_hash_version: claim.codec.content_hash_version(),
             mutation_id: mutation_id,
             version_id: version_id,
             semantic_action: Keyword.get(claim.opts, :semantic_action),
             opts: claim.opts
           }),
         {:ok, version} <-
           authenticate_persisted_version(version, claim, %{
             version_id: version_id,
             mutation_id: mutation_id,
             content_hash: content_hash
           }),
         {:ok, _lines} <-
           adapter.persist_lines(
             tenant,
             document,
             version,
             claim.canonical,
             claim.opts
           ),
         mutation <- insert_mutation!(mutation_attrs),
         {:ok, _version} <- adapter.enqueue_policies(version, tenant.id, claim.opts) do
      {:ok, result(document, version, group, mutation, claim.notifications)}
    end
  end

  defp authenticate_persisted_version(returned, claim, expected) do
    persisted = Repo.get(CanonicalVersion, expected.version_id)

    expected_parent_id = claim.head && claim.head.id

    expected_sequence =
      case claim.head do
        nil -> 1
        %{version_sequence: sequence} when is_integer(sequence) -> sequence + 1
        _invalid_head -> nil
      end

    latest = latest_version(claim.tenant.id, claim.document.id)

    with :ok <- persisted_version_present?(returned, persisted),
         :ok <- persisted_version_return_matches?(returned, persisted),
         :ok <- persisted_version_document_matches?(persisted, claim),
         :ok <- persisted_version_links_match?(persisted, expected, expected_parent_id),
         :ok <- persisted_version_content_matches?(persisted, claim, expected),
         :ok <-
           persisted_version_head_matches?(
             persisted,
             latest,
             expected,
             expected_sequence
           ) do
      {:ok, persisted}
    end
  end

  defp persisted_version_present?(returned, persisted) do
    if is_struct(returned, CanonicalVersion) and not is_nil(persisted),
      do: :ok,
      else: {:error, :persisted_version_missing}
  end

  defp persisted_version_return_matches?(returned, persisted) do
    fields = [
      :id,
      :tenant_id,
      :document_id,
      :document_type,
      :mutation_id,
      :parent_version_id,
      :canonical_content_hash,
      :canonical_content_hash_version,
      :version_sequence,
      :latest
    ]

    if Map.take(returned, fields) == Map.take(persisted, fields),
      do: :ok,
      else: {:error, :persisted_version_return_mismatch}
  end

  defp persisted_version_document_matches?(persisted, claim) do
    if persisted.tenant_id == claim.tenant.id and
         persisted.document_id == claim.document.id and
         persisted.document_type == claim.document_type,
       do: :ok,
       else: {:error, :persisted_version_document_mismatch}
  end

  defp persisted_version_links_match?(persisted, expected, expected_parent_id) do
    if persisted.mutation_id == expected.mutation_id and
         persisted.parent_version_id == expected_parent_id,
       do: :ok,
       else: {:error, :persisted_version_reciprocity_mismatch}
  end

  defp persisted_version_content_matches?(persisted, claim, expected) do
    if persisted.canonical_content_hash == expected.content_hash and
         persisted.canonical_content_hash_version == claim.codec.content_hash_version(),
       do: :ok,
       else: {:error, :persisted_version_content_hash_mismatch}
  end

  defp persisted_version_head_matches?(persisted, latest, expected, expected_sequence) do
    if persisted.version_sequence == expected_sequence and persisted.latest and
         not is_nil(latest) and latest.id == expected.version_id,
       do: :ok,
       else: {:error, :persisted_version_head_mismatch}
  end

  defp persist_rejected(
         %{tenant: tenant, document: document, base: base} = claim,
         reason_code
       ) do
    mutation =
      mutation_attrs(
        Map.put(claim, :document_id, document.id),
        base,
        %{
          document_sequence: next_document_sequence(tenant.id, document.id),
          operation: operation_from_claim(claim),
          outcome: :rejected,
          reason_code: reason_code
        }
      )
      |> insert_mutation!()

    {:rejected, reason_code, mutation}
  end

  defp authenticate_base(_claim, _document_id, %{
         expected_base_version_id: nil,
         expected_base_content_hash: nil
       }),
       do: {:ok, nil}

  defp authenticate_base(
         %{tenant: tenant, codec: codec} = claim,
         document_id,
         event
       ) do
    case Repo.get(CanonicalVersion, event.expected_base_version_id) do
      %CanonicalVersion{
        tenant_id: tenant_id,
        document_id: ^document_id
      } = version
      when tenant_id == tenant.id ->
        with :ok <- validate_head_document_type(claim, version),
             true <- codec.content_hash(version) == event.expected_base_content_hash do
          {:ok, version}
        else
          false -> {:error, :expected_base_content_hash_mismatch}
          {:error, _reason} = error -> error
        end

      _other ->
        {:error, :expected_base_reference_invalid}
    end
  end

  defp mutation_attrs(claim, base, outcome_attrs) do
    %{tenant: tenant, group: group, event: event} = claim
    codec = claim.codec
    base_hash = base && codec.content_hash(base)

    %{
      id: Map.get(outcome_attrs, :id),
      tenant_id: tenant.id,
      schema_version: Map.get(outcome_attrs, :schema_version, 1),
      mutation_group_id: group.id,
      group_ordinal: event.group_ordinal,
      document_type: claim.document_type,
      document_id: claim.document_id,
      document_sequence: Map.get(outcome_attrs, :document_sequence),
      target_locator: claim.target_locator,
      operation: Map.fetch!(outcome_attrs, :operation),
      expected_base_version_id: base && base.id,
      expected_base_content_hash: base_hash,
      result_version_id: Map.get(outcome_attrs, :result_version_id),
      result_content_hash: Map.get(outcome_attrs, :result_content_hash),
      outcome: Map.fetch!(outcome_attrs, :outcome),
      reason_code: Map.get(outcome_attrs, :reason_code),
      causation_mutation_id: event.causation_mutation_id,
      root_mutation_id: event.root_mutation_id,
      command_codec_version: claim.codec_version,
      event_idempotency_scope: claim.event_scope,
      event_idempotency_key: event.event_idempotency_key,
      command: claim.command,
      read_set: codec.read_set(claim.target_locator, base, claim.command),
      write_set: codec.write_set(claim.command, base && base.payload),
      component_digest_codec_version:
        Map.get(outcome_attrs, :component_digest_codec_version, Digest.set_version()),
      intent_digest_codec_version:
        Map.get(outcome_attrs, :intent_digest_codec_version, Digest.mutation_version()),
      mutation_digest_codec_version:
        Map.get(outcome_attrs, :mutation_digest_codec_version, Digest.mutation_version()),
      accepted_at: event.accepted_at
    }
    |> MutationEnvelope.build!()
  end

  defp insert_mutation!(attrs) do
    attrs
    |> then(&struct(CanonicalMutation, &1))
    |> Repo.insert!()
  end

  defp next_document_sequence(tenant_id, document_id) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.document_id == ^document_id
    )
    |> select([mutation], fragment("COALESCE(MAX(?), 0)", mutation.document_sequence))
    |> Repo.one()
    |> Kernel.+(1)
  end

  defp maybe_finalize_effect(effect, opts) do
    if Keyword.get(opts, :finalize_group?, false) do
      case finalize_group_record(effect.mutation_group, :committed) do
        {:ok, group} -> {:ok, %{effect | mutation_group: group}}
        {:error, reason} -> {:error, reason}
      end
    else
      {:ok, effect}
    end
  end

  defp maybe_finalize_rejection(group, opts) do
    if Keyword.get(opts, :finalize_group?, false) do
      finalize_group_record(group, :failed)
    else
      {:ok, group}
    end
  end

  defp finalize_group_record(%LedgerMutationGroup{status: :open} = group, status) do
    now = DateTime.utc_now()

    LedgerMutationGroup
    |> where([candidate], candidate.id == ^group.id and candidate.tenant_id == ^group.tenant_id)
    |> Repo.update_all(set: [status: status, finalized_at: now, updated_at: now])
    |> case do
      {1, _records} -> {:ok, Repo.get!(LedgerMutationGroup, group.id)}
      _other -> {:error, :mutation_group_finalization_failed}
    end
  end

  defp finalize_group_record(%LedgerMutationGroup{status: status} = group, status),
    do: {:ok, group}

  defp finalize_group_record(_group, _status), do: {:error, :mutation_group_status_conflict}

  defp latest_version(tenant_id, document_id) do
    CanonicalVersion
    |> where(
      [version],
      version.tenant_id == ^tenant_id and version.document_id == ^document_id and
        version.latest == true
    )
    |> Repo.all()
    |> case do
      [] -> nil
      [version] -> version
      _corrupt_heads -> Repo.rollback(:document_head_ambiguous)
    end
  end

  defp result(document, version, group, mutation, notifications \\ []) do
    %{
      document: document,
      version: version,
      mutation_group: group,
      mutation: mutation,
      outcome: mutation.outcome,
      payload_hash: version.payload_hash || Hash.compute_hash(version.payload),
      notifications: notifications
    }
  end

  defp rejection_error(reason_code, mutation) do
    {rejection_reason(reason_code),
     %{
       reason_code: reason_code,
       expected_version_id: mutation.expected_base_version_id,
       expected_content_hash: mutation.expected_base_content_hash,
       mutation_id: mutation.id
     }}
  end

  defp rejection_reason("stale_expected_base"), do: :stale_expected_base
  defp rejection_reason(_reason_code), do: :mutation_rejected

  defp operation_from_claim(%{adapter: adapter, command: command, base: base}),
    do: adapter.operation(command, base)

  defp command_codec_version(%{codec: codec, opts: opts}, dependencies) do
    semantic_action = Keyword.get(opts, :semantic_action)
    source_evidence = Keyword.get(opts, :source_evidence)

    codec.version(semantic_action, dependencies, source_evidence)
  end

  defp validate_atomic_companion(context, opts) do
    case Keyword.get(opts, :atomic_companion) do
      nil ->
        ResourceAtomicCompanion.validate(nil, nil, context)

      companion ->
        ResourceAtomicCompanion.validate(
          companion,
          Keyword.get(opts, :atomic_companion_evidence, Keyword.get(opts, :source_evidence)),
          context
        )
    end
  end

  defp prepare_atomic_companion(context, claim) do
    claim.opts
    |> Keyword.get(:atomic_companion)
    |> ResourceAtomicCompanion.prepare(context, claim)
  end

  defp complete_new_event_companion({:ok, effect}, claim, companion_state) do
    complete_atomic_companion(claim, companion_state, effect)
  end

  defp complete_new_event_companion(result, _claim, _companion_state), do: result

  defp complete_atomic_companion(_claim, nil, effect), do: {:ok, effect}

  defp complete_atomic_companion(claim, companion_state, effect) do
    claim.opts
    |> Keyword.fetch!(:atomic_companion)
    |> ResourceAtomicCompanion.complete(companion_state, effect)
  end
end
