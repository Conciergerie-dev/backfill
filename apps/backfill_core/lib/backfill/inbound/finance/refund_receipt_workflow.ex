# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.RefundReceiptWorkflow do
  @moduledoc """
  Canonical RefundReceipt ingestion and authenticated semantic-action workflow.

  Context-free connector and extension hosts retain their classified legacy
  path. Ordinary REST and LiveView commands must supply
  `:actor_provenance` and are routed through the registered shared writer.
  """

  import Ecto.Query

  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.{ReactorHelpers, RefundReceiptReactor}
  alias Backfill.Platform.ConnectionDefaults

  alias Backfill.Provenance.{
    Digest,
    DocumentTypeTransition,
    MutationContext,
    MutationEventContext,
    RefundReceiptCommandIdentity,
    RefundReceiptSourceLink,
    ResourcePropagation,
    StoredIntegrity
  }

  alias Backfill.Provenance.Codecs.RefundReceipt, as: RefundReceiptCodec
  alias Backfill.Provenance.ResourceWriter
  alias Backfill.Provenance.Specs.RefundReceipt, as: RefundReceiptSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}
  alias Backfill.Resources.Finance.RefundReceipt
  alias Backfill.TenantContext

  @document_type RefundReceiptSpec.document_type()
  @legacy_document_type "refund_receipt"

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          RefundReceiptReactor,
          tenant,
          params,
          "inbound.refund_receipt",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  # Explicitly retained for context-free hosts classified legacy_unsupported.
  def update(refund_receipt, attrs, opts \\ []) do
    ReactorHelpers.update_document(refund_receipt, attrs, @legacy_document_type, opts)
  end

  # Explicitly retained for context-free hosts classified legacy_unsupported.
  def delete(refund_receipt, opts \\ []) do
    ReactorHelpers.delete_or_void_document(refund_receipt, @legacy_document_type, opts)
  end

  @doc "Runs one authenticated RefundReceipt lifecycle command through the shared writer."
  def perform_action(tenant, receipt, action, opts \\ [])

  def perform_action(tenant, %RefundReceipt{} = receipt, action, opts)
      when action in [:complete, :void, :delete] and is_list(opts) do
    target_document_id = receipt.id

    with false <-
           Keyword.has_key?(opts, :mutation_context) or Keyword.has_key?(opts, :mutation_event),
         true <- receipt.tenant_id == tenant.id,
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         ^action <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :refund_receipt,
             Keyword.get(opts, :actor),
             Keyword.get(provenance, :surface),
             action,
             command_key,
             provenance
           ),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, payload, accepted_base} <-
           action_payload(mutation_context, receipt, action, event_key),
         actor_event = %{
           route_action: action,
           command_action: :update,
           semantic_action: action,
           event_key: event_key,
           target_document_id: receipt.id,
           mutation_context: mutation_context,
           accepted_base: accepted_base
         },
         {:ok, result} <- bind_and_run_actor_event(tenant, payload, actor_event, opts),
         {:ok, updated} <-
           Procurement.get_canonical_refund_receipt(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      true -> {:error, :refund_receipt_provenance_context_conflict}
      false -> {:error, :tenant_mismatch}
      nil -> {:error, :refund_receipt_action_identity_mismatch}
      :error -> {:error, :refund_receipt_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :refund_receipt_action_identity_mismatch}
    end
  end

  def perform_action(_tenant, _receipt, _action, _opts),
    do: {:error, :refund_receipt_action_invalid}

  defp process_actor_command(tenant, params, provenance, opts)
       when is_map(params) and is_list(provenance) do
    with {:context, false} <-
           {:context,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:ok, route_action} <- Keyword.fetch(provenance, :action),
         {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, command_action, target_document_id} <-
           actor_command_target(route_action, provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :refund_receipt,
             Keyword.get(opts, :actor),
             surface,
             route_action,
             command_key,
             provenance
           ),
         params <-
           params
           |> put_source_identity(command_action, surface, command_key)
           |> put_connection_identity(command_action, tenant),
         :ok <-
           validate_update_invariants(
             mutation_context,
             params,
             command_action,
             target_document_id,
             command_key
           ),
         actor_event = %{
           route_action: route_action,
           command_action: command_action,
           semantic_action: nil,
           event_key: command_key,
           target_document_id: target_document_id,
           mutation_context: mutation_context,
           accepted_base: nil
         },
         {:ok, result} <- run_actor_command(tenant, params, actor_event, opts) do
      {:ok, result}
    else
      {:context, true} -> {:error, :refund_receipt_provenance_context_conflict}
      nil -> {:error, :refund_receipt_action_identity_mismatch}
      :error -> {:error, :refund_receipt_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :refund_receipt_action_identity_mismatch}
    end
  end

  defp process_actor_command(_tenant, _params, _provenance, _opts),
    do: {:error, :refund_receipt_actor_provenance_required}

  defp run_actor_command(tenant, params, %{command_action: :create} = actor_event, opts) do
    case provenance_event_context(
           actor_event.mutation_context,
           params,
           actor_event.event_key,
           nil
         ) do
      {:ok, %MutationEventContext{expected_base_version_id: nil} = mutation_event} ->
        run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts)

      {:ok, %MutationEventContext{}} ->
        {:error, :refund_receipt_create_locator_conflict}

      {:error, {:resource_document_type_transition_required, _legacy_type, @document_type}} ->
        {:error, :refund_receipt_create_locator_conflict}

      {:error, _reason} = error ->
        error
    end
  end

  defp run_actor_command(tenant, params, %{command_action: :update} = actor_event, opts) do
    bind_and_run_actor_event(tenant, params, actor_event, opts)
  end

  defp bind_and_run_actor_event(tenant, params, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :refund_receipt,
           tenant.id,
           params,
           actor_event.target_document_id
         ) do
      {:ok, %{base: base}} ->
        with :ok <- validate_binding_base(actor_event.accepted_base, base) do
          run_actor_event(tenant, params, actor_event, opts)
        end

      {:transition_required, _binding} ->
        transition_and_run_actor_event(tenant, params, actor_event, opts)

      {:error, _reason} = error ->
        error
    end
  end

  defp transition_and_run_actor_event(tenant, params, actor_event, opts) do
    ResourceWriter.with_transition_transaction(opts, fn transaction_opts ->
      run_after_transition_binding(tenant, params, actor_event, transaction_opts)
    end)
  end

  defp run_after_transition_binding(tenant, params, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :refund_receipt,
           tenant.id,
           params,
           actor_event.target_document_id
         ) do
      {:ok, %{base: base}} ->
        with :ok <- validate_binding_base(actor_event.accepted_base, base) do
          run_actor_event(tenant, params, actor_event, opts)
        end

      {:transition_required, %{from_document_type: legacy_type}} ->
        transition_legacy_head(tenant, params, legacy_type, actor_event, opts)

      {:error, _reason} = error ->
        error
    end
  end

  defp transition_legacy_head(tenant, params, legacy_type, actor_event, opts) do
    transition_key = "#{actor_event.event_key}:document-type-transition"

    with {:ok, transition_event} <-
           DocumentTypeTransition.event_context(
             actor_event.mutation_context,
             actor_event.target_document_id,
             legacy_type,
             transition_key
           ),
         :ok <- validate_event_base(actor_event.accepted_base, transition_event),
         {:ok, %{version: transition_version}} <-
           DocumentTypeTransition.transition(
             tenant,
             actor_event.target_document_id,
             legacy_type,
             actor_event.mutation_context,
             transition_event,
             actor: Keyword.get(opts, :actor),
             finalize_group?: false
           ) do
      actor_event = %{actor_event | accepted_base: base_reference(transition_version)}
      run_actor_event(tenant, params, actor_event, opts)
    end
  end

  defp run_actor_event(tenant, params, actor_event, opts) do
    with {:ok, mutation_event} <-
           provenance_event_context(
             actor_event.mutation_context,
             params,
             actor_event.event_key,
             actor_event.target_document_id
           ) do
      run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts)
    end
  end

  defp run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts) do
    with :ok <- validate_event_base(actor_event.accepted_base, mutation_event),
         {:ok, companion_opts} <-
           source_link_companion_opts(actor_event, params) do
      reactor_opts =
        opts
        |> Keyword.merge(
          command_action: actor_event.command_action,
          default_connection?: false,
          mutation_context: actor_event.mutation_context,
          mutation_event: mutation_event,
          quarantine?: false
        )
        |> Keyword.merge(companion_opts)

      reactor_opts =
        if actor_event.semantic_action,
          do: Keyword.put(reactor_opts, :semantic_action, actor_event.semantic_action),
          else: reactor_opts

      ReactorHelpers.process_with_reactor(
        RefundReceiptReactor,
        tenant,
        params,
        "inbound.refund_receipt",
        reactor_opts
      )
    end
  end

  defp provenance_event_context(context, params, event_key, target_document_id) do
    ResourcePropagation.event_context(:refund_receipt, context, params, event_key,
      target_document_id: target_document_id
    )
  rescue
    Ecto.MultipleResultsError -> {:error, :resource_update_target_ambiguous}
    ArgumentError -> {:error, :resource_update_target_ambiguous}
  end

  defp action_payload(%MutationContext{} = context, receipt, action, event_key) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        context
        |> find_action_mutation(event_key)
        |> action_payload_from_mutation(context.tenant_id, receipt, action)
      end)
    end)
  end

  defp action_payload_from_mutation(
         %CanonicalMutation{
           document_id: document_id,
           command: %{
             "semantic_action" => semantic_action,
             "input_payload" => payload
           }
         } = mutation,
         _tenant_id,
         %RefundReceipt{id: document_id, source_id: source_id},
         action
       ) do
    if semantic_action == Atom.to_string(action) do
      {:ok,
       payload
       |> Map.put("refund_id", source_id)
       |> Map.put("source_id", source_id),
       %{
         version_id: mutation.expected_base_version_id,
         content_hash: mutation.expected_base_content_hash,
         retry?: true
       }}
    else
      {:error, :resource_update_target_mismatch}
    end
  end

  defp action_payload_from_mutation(
         %CanonicalMutation{},
         _tenant_id,
         %RefundReceipt{},
         _action
       ),
       do: {:error, :resource_update_target_mismatch}

  defp action_payload_from_mutation(nil, tenant_id, %RefundReceipt{} = receipt, action) do
    locator = receipt_locator(receipt)

    with {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             tenant_id,
             receipt.id,
             [@document_type, @legacy_document_type]
           ),
         ^locator <- receipt_locator(head.payload),
         :ok <- validate_action_state(action, Map.get(head.payload, "status")) do
      payload =
        head.payload
        |> Map.put("refund_id", receipt.source_id)
        |> Map.put("source_id", receipt.source_id)
        |> Map.put("source_system", receipt.source_system)
        |> Map.put("connection_id", receipt.connection_id)
        |> action_effect(action)

      {:ok, payload, base_reference(head)}
    else
      {:error, :stored_history_missing} -> {:error, :resource_head_missing}
      {:error, :refund_receipt_action_state_invalid} = error -> error
      {:error, _integrity_reason} -> {:error, :resource_head_integrity_invalid}
      _locator_mismatch -> {:error, :resource_update_target_mismatch}
    end
  end

  defp action_effect(payload, :complete), do: Map.put(payload, "status", "succeeded")

  defp action_effect(payload, action) when action in [:void, :delete],
    do: Map.put(payload, "status", "canceled")

  defp validate_action_state(:complete, status) when status in ["pending", :pending], do: :ok

  defp validate_action_state(:complete, _status),
    do: {:error, :refund_receipt_action_state_invalid}

  defp validate_action_state(action, status)
       when action in [:void, :delete] and status in ["canceled", :canceled],
       do: {:error, :refund_receipt_action_state_invalid}

  defp validate_action_state(action, _status) when action in [:void, :delete], do: :ok

  defp find_action_mutation(context, event_key) do
    event_scope = "#{context.idempotency_scope}:refund_receipt"
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key)
    group_attrs = MutationContext.to_group_attributes(context)

    group =
      LedgerMutationGroup
      |> where(
        [group],
        group.tenant_id == ^context.tenant_id and
          group.idempotency_scope == ^group_attrs.idempotency_scope and
          group.idempotency_key_hash == ^group_attrs.idempotency_key_hash
      )
      |> Repo.one()

    if group do
      CanonicalMutation
      |> where(
        [mutation],
        mutation.tenant_id == ^context.tenant_id and
          mutation.mutation_group_id == ^group.id and
          mutation.event_idempotency_scope == ^event_scope and
          mutation.event_idempotency_key_hash == ^event_key_hash
      )
      |> Repo.one()
    end
  end

  defp actor_command_target(:create, provenance) do
    if Keyword.has_key?(provenance, :target_document_id) do
      {:error, :refund_receipt_create_target_not_allowed}
    else
      {:ok, :create, nil}
    end
  end

  defp actor_command_target(:update, provenance) do
    case Keyword.fetch(provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, :update, target_document_id}

      _missing_or_invalid ->
        {:error, :refund_receipt_update_target_required}
    end
  end

  defp actor_command_target(_action, _provenance),
    do: {:error, :refund_receipt_action_identity_mismatch}

  defp put_source_identity(params, :create, surface, command_key) do
    source_id =
      Map.get(params, "refund_id") || Map.get(params, "source_id") ||
        RefundReceiptCommandIdentity.generated_source_id(surface, command_key)

    params
    |> Map.put("refund_id", source_id)
    |> Map.put("source_id", source_id)
    |> Map.put("source_system", Atom.to_string(surface))
  end

  defp put_source_identity(params, :update, _surface, _command_key), do: params

  defp put_connection_identity(params, :create, tenant) do
    Map.put(params, "connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
  end

  defp put_connection_identity(params, :update, _tenant), do: params

  defp validate_update_invariants(_context, _params, :create, nil, _event_key), do: :ok

  defp validate_update_invariants(
         %MutationContext{} = context,
         params,
         :update,
         target_document_id,
         event_key
       ) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        validate_unaccepted_update(
          find_action_mutation(context, event_key),
          context.tenant_id,
          target_document_id,
          params
        )
      end)
    end)
  end

  defp validate_unaccepted_update(%CanonicalMutation{}, _tenant_id, _target_id, _params),
    do: :ok

  defp validate_unaccepted_update(nil, tenant_id, target_document_id, params) do
    case StoredIntegrity.current_head(
           tenant_id,
           target_document_id,
           [@document_type, @legacy_document_type]
         ) do
      {:ok, %{version: head}} ->
        validate_update_head(params, head.payload)

      {:error, :stored_history_missing} ->
        {:error, :resource_head_missing}

      {:error, _integrity_reason} ->
        {:error, :resource_head_integrity_invalid}
    end
  end

  defp validate_update_head(params, head_payload) do
    requested_status = Map.get(params, "status")
    current_status = Map.get(head_payload, "status")

    cond do
      requested_status not in [nil, current_status, to_string(current_status)] ->
        {:error, :refund_receipt_status_transition_required}

      origin_reference(params) != origin_reference(head_payload) ->
        {:error, :refund_receipt_source_link_change_forbidden}

      true ->
        :ok
    end
  end

  defp source_link_companion_opts(
         %{command_action: :create, mutation_context: context},
         params
       ) do
    case RefundReceiptSourceLink.new(context, params) do
      {:ok, nil} ->
        {:ok, []}

      {:ok, companion} ->
        {:ok,
         [
           atomic_companion: companion,
           atomic_companion_evidence: companion.source_evidence
         ]}

      {:error, _reason} = error ->
        error
    end
  end

  defp source_link_companion_opts(%{command_action: :update}, _params), do: {:ok, []}

  defp origin_reference(payload) do
    metadata = Map.get(payload, "source_metadata") || %{}

    {
      Map.get(metadata, "origin_document_type"),
      Map.get(metadata, "origin_document_id")
    }
  end

  defp receipt_locator(%RefundReceipt{} = receipt) do
    %{
      "connection_id" => receipt.connection_id,
      "source_id" => receipt.source_id,
      "source_system" => receipt.source_system
    }
  end

  defp receipt_locator(payload) when is_map(payload) do
    payload
    |> RefundReceiptCodec.normalize_payload()
    |> RefundReceiptCodec.target_locator!()
  rescue
    ArgumentError -> :invalid
  end

  defp base_reference(version) do
    %{
      version_id: version.id,
      content_hash: StoredIntegrity.content_hash(version),
      retry?: false
    }
  end

  defp validate_binding_base(nil, _base), do: :ok
  defp validate_binding_base(%{retry?: true}, _base), do: :ok

  defp validate_binding_base(expected, base) do
    if expected.version_id == base.id and
         expected.content_hash == RefundReceiptCodec.content_hash(base) do
      :ok
    else
      {:error, :stale_expected_base}
    end
  end

  defp validate_event_base(nil, _event), do: :ok

  defp validate_event_base(expected, event),
    do: MutationEventContext.validate_base(expected, event)
end
