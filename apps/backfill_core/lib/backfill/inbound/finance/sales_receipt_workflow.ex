# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.SalesReceiptWorkflow do
  @moduledoc """
  Canonical sales_receipt ingestion workflow.
  """
  import Ecto.Query

  alias Backfill.Domains.Finance
  alias Backfill.Inbound.Finance.{SalesReceiptReactor, ReactorHelpers}
  alias Backfill.Platform.ConnectionDefaults

  alias Backfill.Provenance.{
    Digest,
    DocumentTypeTransition,
    MutationContext,
    MutationEventContext,
    ResourcePropagation,
    StoredIntegrity
  }

  alias Backfill.Provenance.Codecs.SalesReceipt, as: SalesReceiptCodec
  alias Backfill.Provenance.ResourceWriter
  alias Backfill.Provenance.Specs.SalesReceipt, as: SalesReceiptSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}
  alias Backfill.Resources.Finance.SalesReceipt
  alias Backfill.TenantContext

  @document_type SalesReceiptSpec.document_type()
  @semantic_actions [:submit, :approve, :reject, :void, :delete]

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          SalesReceiptReactor,
          tenant,
          params,
          "inbound.sales_receipt",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  def update(sales_receipt, attrs, opts \\ []) do
    ReactorHelpers.update_document(sales_receipt, attrs, @document_type, opts)
  end

  def submit(sales_receipt, opts \\ []) do
    ReactorHelpers.mutate_and_version(
      sales_receipt,
      %{},
      :submit_for_approval,
      @document_type,
      opts
    )
  end

  def approve(sales_receipt, opts \\ []) do
    attrs = %{approved_by: ReactorHelpers.approval_actor_label(opts)}
    ReactorHelpers.mutate_and_version(sales_receipt, attrs, :approve, @document_type, opts)
  end

  def reject(sales_receipt, opts \\ []) do
    ReactorHelpers.mutate_and_version(sales_receipt, %{}, :reject, @document_type, opts)
  end

  def void(sales_receipt, opts \\ []) do
    ReactorHelpers.mutate_document(sales_receipt, %{}, :void, opts)
  end

  def delete(sales_receipt, opts \\ []) do
    ReactorHelpers.delete_or_void_document(sales_receipt, @document_type, opts)
  end

  @doc "Runs one authenticated semantic SalesReceipt action through the atomic writer."
  def perform_action(tenant, sales_receipt, action, opts \\ [])

  def perform_action(tenant, %SalesReceipt{} = sales_receipt, action, opts)
      when action in @semantic_actions do
    target_document_id = sales_receipt.id

    with {:provenance_context_conflict, false} <-
           {:provenance_context_conflict,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:tenant_match, true} <- {:tenant_match, sales_receipt.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         ^action <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, route_action, mutation_context} <-
           action_context(opts, provenance, action, command_key),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, payload, accepted_base} <-
           action_payload(mutation_context, sales_receipt, action, route_action, event_key),
         actor_event =
           actor_event(
             route_action,
             action,
             command_key,
             event_key,
             sales_receipt.id,
             mutation_context,
             accepted_base
           ),
         {:ok, result} <-
           bind_and_run_actor_event(tenant, payload, actor_event, opts),
         {:ok, updated} <-
           Finance.get_sales_receipt(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      {:provenance_context_conflict, true} ->
        {:error, :sales_receipt_provenance_context_conflict}

      {:tenant_match, false} ->
        {:error, :tenant_mismatch}

      :error ->
        {:error, :sales_receipt_actor_provenance_required}

      {:error, _reason} = error ->
        error

      _identity_mismatch ->
        {:error, :sales_receipt_action_identity_mismatch}
    end
  end

  def perform_action(_tenant, _sales_receipt, _action, _opts),
    do: {:error, :sales_receipt_action_invalid}

  @doc "Deterministically submits then approves one SalesReceipt in one authenticated group."
  def post(tenant, sales_receipt, opts \\ [])

  def post(tenant, %SalesReceipt{} = sales_receipt, opts) do
    target_document_id = sales_receipt.id

    with {:tenant_match, true} <- {:tenant_match, sales_receipt.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         :post <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, route_action, mutation_context} <-
           action_context(opts, provenance, :submit, command_key),
         {:route_action, :post} <- {:route_action, route_action} do
      run_post_command(tenant, sales_receipt, mutation_context, command_key, opts)
    else
      {:tenant_match, false} -> {:error, :tenant_mismatch}
      {:route_action, _action} -> {:error, :sales_receipt_action_identity_mismatch}
      :error -> {:error, :sales_receipt_actor_provenance_required}
      {:error, _reason} = error -> error
      _identity_mismatch -> {:error, :sales_receipt_action_identity_mismatch}
    end
  end

  def post(_tenant, _sales_receipt, _opts), do: {:error, :sales_receipt_action_invalid}

  defp prepare_action_event(
         mutation_context,
         sales_receipt,
         action,
         route_action,
         command_key,
         event_key
       ) do
    with {:ok, payload, accepted_base} <-
           action_payload(
             mutation_context,
             sales_receipt,
             action,
             route_action,
             event_key
           ) do
      {:ok, payload,
       actor_event(
         route_action,
         action,
         command_key,
         event_key,
         sales_receipt.id,
         mutation_context,
         accepted_base
       )}
    end
  end

  defp run_post_command(tenant, sales_receipt, mutation_context, command_key, opts) do
    submit_key = command_key <> ":submit"

    submit_result =
      with {:ok, payload, actor_event} <-
             prepare_action_event(
               mutation_context,
               sales_receipt,
               :submit,
               :post,
               command_key,
               submit_key
             ) do
        bind_and_run_actor_event(
          tenant,
          payload,
          actor_event,
          Keyword.put(opts, :finalize_mutation_group?, false)
        )
      end

    case submit_result do
      {:ok, submitted_result} ->
        run_post_approval(
          tenant,
          submitted_result.document_id,
          mutation_context,
          command_key,
          opts
        )

      {:error, reason} ->
        finalize_command_error(mutation_context, :failed, reason)
    end
  end

  defp run_post_approval(
         tenant,
         document_id,
         mutation_context,
         command_key,
         opts
       ) do
    actor = Keyword.get(opts, :actor)
    approve_key = command_key <> ":approve"

    approve_result =
      with {:ok, submitted} <-
             Finance.get_sales_receipt(document_id, tenant: tenant.id, actor: actor),
           {:ok, payload, actor_event} <-
             prepare_action_event(
               mutation_context,
               submitted,
               :approve,
               :post,
               command_key,
               approve_key
             ),
           {:ok, approved_result} <-
             bind_and_run_actor_event(
               tenant,
               payload,
               actor_event,
               Keyword.put(opts, :finalize_mutation_group?, false)
             ),
           {:ok, approved} <-
             Finance.get_sales_receipt(approved_result.document_id,
               tenant: tenant.id,
               actor: actor
             ),
           {:ok, _group} <- SalesReceiptSpec.writer().finalize_group(mutation_context, :committed) do
        {:ok, approved}
      end

    case approve_result do
      {:ok, _approved} = result ->
        result

      {:error, reason} ->
        finalize_command_error(mutation_context, :partial, reason)
    end
  end

  defp finalize_command_error(context, status, reason) do
    case SalesReceiptSpec.writer().finalize_group(context, status) do
      {:ok, group} -> {:error, {:sales_receipt_post_command_terminal, group.status, reason}}
      {:error, :mutation_group_not_found} -> {:error, reason}
      {:error, :mutation_group_status_conflict} -> {:error, reason}
      {:error, finalize_reason} -> {:error, finalize_reason}
    end
  end

  defp process_actor_command(tenant, params, actor_provenance, opts)
       when is_list(actor_provenance) and is_map(params) do
    with false <-
           Keyword.has_key?(opts, :mutation_context) or Keyword.has_key?(opts, :mutation_event),
         {:ok, surface} <- Keyword.fetch(actor_provenance, :surface),
         {:ok, action} <- Keyword.fetch(actor_provenance, :action),
         {:ok, command_key} <- Keyword.fetch(actor_provenance, :idempotency_key),
         {:ok, target_document_id} <- update_target(action, actor_provenance),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :sales_receipt,
             Keyword.get(opts, :actor),
             surface,
             action,
             command_key,
             actor_provenance
           ) do
      params =
        params
        |> put_source_identity(action, surface, command_key)
        |> force_create_lifecycle(action)
        |> put_connection_identity(action, surface, tenant)

      process_actor_event(
        tenant,
        params,
        action,
        command_key,
        target_document_id,
        mutation_context,
        opts
      )
    else
      true -> {:error, :sales_receipt_provenance_context_conflict}
      :error -> {:error, :sales_receipt_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp process_actor_command(_tenant, _params, _actor_provenance, _opts),
    do: {:error, :sales_receipt_actor_provenance_required}

  defp process_actor_event(
         tenant,
         params,
         :create,
         command_key,
         nil,
         mutation_context,
         opts
       ) do
    actor_event =
      actor_event(:create, nil, command_key, command_key, nil, mutation_context, nil)

    case provenance_event_context(mutation_context, params, command_key, nil) do
      {:ok, %MutationEventContext{expected_base_version_id: nil} = mutation_event} ->
        run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts)

      {:ok, %MutationEventContext{}} ->
        {:error, :sales_receipt_create_locator_conflict}

      {:error, {:resource_document_type_transition_required, _legacy_type, @document_type}} ->
        {:error, :sales_receipt_create_locator_conflict}

      {:error, _reason} = error ->
        error
    end
  end

  defp process_actor_event(
         tenant,
         params,
         :update,
         command_key,
         target_document_id,
         mutation_context,
         opts
       ) do
    actor_event =
      actor_event(
        :update,
        nil,
        command_key,
        command_key,
        target_document_id,
        mutation_context,
        nil
      )

    bind_and_run_actor_event(tenant, params, actor_event, opts)
  end

  defp bind_and_run_actor_event(tenant, params, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :sales_receipt,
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
           :sales_receipt,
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
           ),
         :ok <- validate_event_base(actor_event.accepted_base, mutation_event) do
      run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts)
    end
  end

  defp run_actor_event_with_context(tenant, params, actor_event, mutation_event, opts) do
    ReactorHelpers.process_with_reactor(
      SalesReceiptReactor,
      tenant,
      params,
      "inbound.sales_receipt",
      opts
      |> Keyword.merge(
        command_action: actor_event.command_action,
        default_connection?: false,
        mutation_context: actor_event.mutation_context,
        mutation_event: mutation_event,
        quarantine?: false
      )
      |> maybe_put_semantic_action(actor_event.semantic_action)
    )
  end

  defp provenance_event_context(context, params, event_key, target_document_id) do
    ResourcePropagation.event_context(:sales_receipt, context, params, event_key,
      target_document_id: target_document_id
    )
  rescue
    Ecto.MultipleResultsError -> {:error, :resource_update_target_ambiguous}
  end

  defp actor_event(
         command_action,
         semantic_action,
         command_key,
         event_key,
         target_document_id,
         mutation_context,
         accepted_base
       ) do
    %{
      command_action: command_action,
      semantic_action: semantic_action,
      command_key: command_key,
      event_key: event_key,
      target_document_id: target_document_id,
      mutation_context: mutation_context,
      accepted_base: accepted_base
    }
  end

  defp action_context(opts, provenance, semantic_action, command_key) do
    with {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, route_action} <- Keyword.fetch(provenance, :action),
         :ok <- validate_route_action(route_action, semantic_action),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :sales_receipt,
             Keyword.get(opts, :actor),
             surface,
             route_action,
             command_key,
             provenance
           ) do
      {:ok, route_action, mutation_context}
    else
      :error -> {:error, :sales_receipt_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp validate_route_action(action, action), do: :ok
  defp validate_route_action(:post, action) when action in [:submit, :approve], do: :ok

  defp validate_route_action(_route_action, _semantic_action),
    do: {:error, :sales_receipt_action_identity_mismatch}

  defp action_payload(
         %MutationContext{} = context,
         sales_receipt,
         action,
         route_action,
         event_key
       ) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        do_action_payload(context, sales_receipt, action, route_action, event_key)
      end)
    end)
  end

  defp do_action_payload(context, sales_receipt, action, route_action, event_key) do
    mutation = find_action_mutation(context, event_key)
    action_name = Atom.to_string(action)

    case mutation do
      %CanonicalMutation{
        document_id: document_id,
        command: %{
          "semantic_action" => stored_action,
          "input_payload" => payload
        }
      }
      when document_id == sales_receipt.id and stored_action == action_name ->
        {:ok, Map.put(payload, "receipt_id", sales_receipt.source_id),
         %{
           version_id: mutation.expected_base_version_id,
           content_hash: mutation.expected_base_content_hash,
           retry?: true
         }}

      %CanonicalMutation{document_id: document_id} when document_id != sales_receipt.id ->
        {:error, :resource_update_target_mismatch}

      %CanonicalMutation{} ->
        {:error, :sales_receipt_action_identity_mismatch}

      nil ->
        build_action_payload(context.tenant_id, sales_receipt, action, route_action)
    end
  end

  defp find_action_mutation(context, event_key) do
    event_scope = "#{context.idempotency_scope}:sales_receipt"
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key)
    group = find_actor_group(context)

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

  defp find_actor_group(context) do
    group_attrs = MutationContext.to_group_attributes(context)

    LedgerMutationGroup
    |> where(
      [group],
      group.tenant_id == ^context.tenant_id and
        group.idempotency_scope == ^group_attrs.idempotency_scope and
        group.idempotency_key_hash == ^group_attrs.idempotency_key_hash
    )
    |> Repo.one()
  end

  defp build_action_payload(tenant_id, sales_receipt, action, route_action) do
    locator = %{
      "connection_id" => sales_receipt.connection_id,
      "source_id" => sales_receipt.source_id,
      "source_system" => sales_receipt.source_system
    }

    with {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             tenant_id,
             sales_receipt.id,
             ["finance.sales_receipt", "sales_receipt"]
           ),
         {:ok, head_locator} <- sales_receipt_target_locator(head.payload),
         ^locator <- head_locator,
         :ok <- validate_action_state(head.payload, action, route_action) do
      payload =
        head.payload
        |> Map.put("receipt_id", sales_receipt.source_id)
        |> Map.put("source_id", sales_receipt.source_id)
        |> Map.put("source_system", sales_receipt.source_system)
        |> Map.put("connection_id", sales_receipt.connection_id)
        |> apply_action(action)

      {:ok, payload, base_reference(head)}
    else
      {:error, :stored_history_missing} -> {:error, :resource_head_missing}
      {:error, :sales_receipt_action_state_invalid} = error -> error
      {:error, :resource_update_target_mismatch} = error -> error
      {:error, _integrity_reason} -> {:error, :resource_head_integrity_invalid}
      _locator_mismatch -> {:error, :resource_update_target_mismatch}
    end
  end

  defp sales_receipt_target_locator(payload) do
    {:ok, payload |> SalesReceiptCodec.normalize_payload() |> SalesReceiptCodec.target_locator!()}
  rescue
    ArgumentError -> {:error, :resource_update_target_mismatch}
  end

  defp validate_action_state(payload, action, route_action) do
    status = Map.get(payload, "approval_status") || Map.get(payload, "status")
    validate_action_status(status, action, route_action)
  end

  # These preflight rules mirror the SalesReceipt Ash action guards. The Ash
  # actions remain the final transactional authority.
  defp validate_action_status(status, :submit, _route_action)
       when status in ["draft", :draft],
       do: :ok

  defp validate_action_status(status, :approve, _route_action)
       when status in ["draft", :draft, "pending_approval", :pending_approval],
       do: :ok

  defp validate_action_status(status, :reject, _route_action)
       when status in ["pending_approval", :pending_approval],
       do: :ok

  defp validate_action_status(status, action, _route_action)
       when status in ["draft", :draft, "pending_approval", :pending_approval] and
              action in [:void, :delete],
       do: :ok

  defp validate_action_status(_status, _action, _route_action),
    do: {:error, :sales_receipt_action_state_invalid}

  defp apply_action(payload, :submit) do
    payload
    |> Map.put("approval_status", "pending_approval")
    |> Map.put("status", "pending_approval")
  end

  defp apply_action(payload, :approve) do
    payload
    |> Map.put("approval_status", "approved")
    |> Map.put("status", "approved")
  end

  defp apply_action(payload, :reject) do
    payload
    |> Map.put("approval_status", "rejected")
    |> Map.put("status", "rejected")
  end

  defp apply_action(payload, action) when action in [:void, :delete] do
    payload
    |> Map.put("approval_status", "void")
    |> Map.put("status", "void")
  end

  defp base_reference(version) do
    %{
      version_id: version.id,
      content_hash: SalesReceiptCodec.content_hash(version),
      retry?: false
    }
  end

  defp validate_binding_base(nil, _base), do: :ok
  defp validate_binding_base(%{retry?: true}, _base), do: :ok

  defp validate_binding_base(expected, base) do
    if expected.version_id == base.id and
         expected.content_hash == SalesReceiptCodec.content_hash(base) do
      :ok
    else
      {:error, :stale_expected_base}
    end
  end

  defp validate_event_base(nil, _event), do: :ok

  defp validate_event_base(expected, event),
    do: MutationEventContext.validate_base(expected, event)

  defp maybe_put_semantic_action(opts, nil), do: opts
  defp maybe_put_semantic_action(opts, action), do: Keyword.put(opts, :semantic_action, action)

  defp update_target(:create, actor_provenance) do
    if Keyword.has_key?(actor_provenance, :target_document_id) do
      {:error, :sales_receipt_create_target_not_allowed}
    else
      {:ok, nil}
    end
  end

  defp update_target(:update, actor_provenance) do
    case Keyword.fetch(actor_provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, target_document_id}

      _missing_or_invalid ->
        {:error, :sales_receipt_update_target_required}
    end
  end

  defp update_target(_action, _actor_provenance),
    do: {:error, :sales_receipt_actor_provenance_required}

  defp put_connection_identity(params, :create, surface, tenant)
       when surface in [:api, :mcp, :ui] do
    Map.put(params, "connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
  end

  defp put_connection_identity(params, _action, _surface, _tenant), do: params

  defp put_source_identity(params, :create, surface, command_key) do
    {_scope, source_digest} =
      Digest.idempotency("sales_receipt-generated-source:#{surface}", command_key)

    source_id = "#{surface}-#{source_digest}"

    params
    |> Map.put("receipt_id", source_id)
    |> Map.put("source_id", source_id)
    |> Map.put("source_system", Atom.to_string(surface))
  end

  defp put_source_identity(params, :update, _surface, _command_key), do: params

  defp force_create_lifecycle(params, :create) do
    params
    |> Map.put("approval_status", "draft")
    |> Map.put("status", "draft")
  end

  defp force_create_lifecycle(params, _action), do: params
end
