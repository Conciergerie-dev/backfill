# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CreditMemoWorkflow do
  @moduledoc """
  Canonical credit memo ingestion workflow.
  """

  alias Backfill.Domains.Procurement
  alias Backfill.Finance.CreditBalance
  alias Backfill.Inbound.Finance.{CreditMemoReactor, ReactorHelpers}
  alias Backfill.Inbound.Finance.CreditMemoWorkflow.CreditApplications
  alias Backfill.Inbound.Finance.CreditMemoWorkflow.UpdatePayload
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Provenance.BulkResult

  alias Backfill.Provenance.{
    CreditMemoSourceLink,
    Digest,
    DocumentTypeTransition,
    MutationEventContext,
    ResourcePropagation,
    StoredIntegrity
  }

  alias Backfill.Provenance.ResourceWriter
  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Resources.Finance.CreditMemo

  @document_type CreditMemoSpec.document_type()

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          CreditMemoReactor,
          tenant,
          params,
          "inbound.credit_memo",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  def update(credit_memo, attrs, opts \\ []) do
    ReactorHelpers.update_document(credit_memo, attrs, @document_type, opts)
  end

  def submit(credit_memo, opts \\ []) do
    ReactorHelpers.mutate_and_version(
      credit_memo,
      %{},
      :submit_for_approval,
      @document_type,
      opts
    )
  end

  def approve(credit_memo, opts \\ []) do
    attrs = %{approved_by: ReactorHelpers.approval_actor_label(opts)}
    ReactorHelpers.mutate_document(credit_memo, attrs, :approve, opts)
  end

  def reject(credit_memo, opts \\ []) do
    ReactorHelpers.mutate_and_version(credit_memo, %{}, :reject, @document_type, opts)
  end

  def void(credit_memo, opts \\ []) do
    ReactorHelpers.mutate_document(credit_memo, %{}, :void, opts)
  end

  def delete(credit_memo, opts \\ []) do
    ReactorHelpers.delete_or_void_document(credit_memo, @document_type, opts)
  end

  @doc "Runs one authenticated semantic CreditMemo action through the atomic writer."
  def perform_action(tenant, credit_memo, action, opts \\ [])

  def perform_action(tenant, %CreditMemo{} = credit_memo, action, opts)
      when action in [:submit, :approve, :reject, :void, :delete] and is_list(opts) do
    target_document_id = credit_memo.id

    with {:context, false} <-
           {:context,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:tenant, true} <- {:tenant, credit_memo.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, route_action, mutation_context} <-
           action_context(opts, provenance, action, command_key),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, authorized} <- authorized_credit_memo(tenant, credit_memo, opts),
         {:ok, payload, actor_event} <-
           prepare_action_event(
             mutation_context,
             authorized,
             action,
             route_action,
             command_key,
             event_key
           ),
         {:ok, event_opts} <-
           CreditApplications.lifecycle_application_opts(
             tenant,
             authorized,
             action,
             route_action,
             event_key,
             payload,
             mutation_context,
             opts
           ),
         {:ok, result} <- bind_and_run_actor_event(tenant, payload, actor_event, event_opts),
         {:ok, updated} <-
           Procurement.get_canonical_credit_memo(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      {:context, true} -> {:error, :credit_memo_provenance_context_conflict}
      {:tenant, false} -> {:error, :tenant_mismatch}
      nil -> {:error, :credit_memo_action_identity_mismatch}
      :error -> {:error, :credit_memo_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :credit_memo_action_identity_mismatch}
    end
  end

  def perform_action(_tenant, _credit_memo, _action, _opts),
    do: {:error, :credit_memo_action_invalid}

  @doc "Deterministically submits then approves one CreditMemo in one authenticated group."
  def post(tenant, credit_memo, opts \\ [])

  def post(tenant, %CreditMemo{} = credit_memo, opts) when is_list(opts) do
    target_document_id = credit_memo.id

    with {:tenant, true} <- {:tenant, credit_memo.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, :post, mutation_context} <-
           action_context(opts, provenance, :submit, command_key),
         ^target_document_id <- Keyword.get(provenance, :target_document_id) do
      run_post_command(tenant, credit_memo, mutation_context, command_key, opts)
    else
      {:tenant, false} -> {:error, :tenant_mismatch}
      nil -> {:error, :credit_memo_action_identity_mismatch}
      :error -> {:error, :credit_memo_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :credit_memo_action_identity_mismatch}
    end
  end

  def post(_tenant, _credit_memo, _opts), do: {:error, :credit_memo_action_invalid}

  @doc "Runs the authenticated CreditMemo list void command as one mutation group."
  def perform_bulk_action(tenant, credit_memos, action, opts \\ [])

  def perform_bulk_action(tenant, credit_memos, :void, opts)
      when is_list(credit_memos) and is_list(opts) do
    with {:selection, [_ | _] = sorted} <-
           {:selection, Enum.sort_by(credit_memos, & &1.id)},
         {:duplicates, false} <-
           {:duplicates, length(sorted) != length(Enum.uniq_by(sorted, & &1.id))},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:surface, :ui} <- {:surface, Keyword.get(provenance, :surface)},
         {:route_action, :bulk_void} <-
           {:route_action, Keyword.get(provenance, :action)},
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         target_ids = Enum.map(sorted, & &1.id),
         intent_digest =
           Digest.component("credit-memo-bulk-command", %{
             "action" => "void",
             "target_ids" => target_ids
           }),
         provenance =
           provenance
           |> Keyword.put(:correlation_id, intent_digest)
           |> Keyword.put(:idempotency_scope, "credit_memo:ui:bulk"),
         {:ok, :bulk_void, mutation_context} <-
           action_context(opts, provenance, :void, command_key),
         prepared <-
           prepare_bulk_targets(
             tenant,
             sorted,
             command_key,
             mutation_context,
             opts
           ),
         {:ok, _group} <- CreditMemoSpec.writer().begin_group(mutation_context),
         results <- run_bulk_targets(tenant, prepared, opts),
         {:ok, group} <- BulkResult.finalize(CreditMemoSpec.writer(), mutation_context, results) do
      success_count = Enum.count(results, &match?(%{result: {:ok, _}}, &1))
      failure_count = length(results) - success_count

      {:ok,
       %{
         action: :void,
         results: results,
         success_count: success_count,
         failure_count: failure_count,
         group_id: group && group.id,
         group_status: BulkResult.status(success_count, failure_count)
       }}
    else
      {:selection, []} ->
        {:error, :credit_memo_bulk_selection_required}

      {:duplicates, true} ->
        {:error, :credit_memo_bulk_selection_duplicate}

      {:surface, _surface} ->
        {:error, :credit_memo_bulk_surface_invalid}

      {:route_action, _action} ->
        {:error, :credit_memo_action_identity_mismatch}

      {:error, :group_idempotency_conflict} ->
        {:error, :credit_memo_bulk_command_identity_mismatch}

      :error ->
        {:error, :credit_memo_actor_provenance_required}

      {:error, _reason} = error ->
        error
    end
  end

  def perform_bulk_action(_tenant, _credit_memos, _action, _opts),
    do: {:error, :credit_memo_bulk_action_invalid}

  @doc "Applies new amounts while retaining the memo's other active Invoice applications."
  def apply_credit(tenant, credit_memo, allocations, opts \\ [])

  def apply_credit(tenant, %CreditMemo{} = credit_memo, allocations, opts)
      when is_map(allocations) and map_size(allocations) > 0 and is_list(opts) do
    perform_application(tenant, credit_memo, :apply, allocations, opts)
  end

  def apply_credit(_tenant, _credit_memo, _allocations, _opts),
    do: {:error, :no_allocations}

  @doc "Withdraws one Invoice application through the reciprocal atomic companion."
  def unapply_credit(tenant, credit_memo, invoice_id, opts \\ [])

  def unapply_credit(tenant, %CreditMemo{} = credit_memo, invoice_id, opts)
      when is_binary(invoice_id) and is_list(opts) do
    perform_application(tenant, credit_memo, :unapply, invoice_id, opts)
  end

  def unapply_credit(_tenant, _credit_memo, _invoice_id, _opts),
    do: {:error, :credit_memo_invoice_id_invalid}

  defp perform_application(tenant, credit_memo, action, change, opts) do
    target_document_id = credit_memo.id

    with {:context, false} <-
           {:context,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:tenant, true} <- {:tenant, credit_memo.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         ^action <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, normalized_change} <-
           CreditApplications.normalized_application_change(action, change),
         intent_digest =
           Digest.component("credit-memo-application-command", %{
             "action" => Atom.to_string(action),
             "change" => normalized_change,
             "credit_memo_id" => credit_memo.id
           }),
         provenance =
           provenance
           |> Keyword.put(:correlation_id, intent_digest)
           |> Keyword.put_new(:idempotency_scope, "credit_memo:ui:application"),
         {:ok, ^action, mutation_context} <-
           action_context(opts, provenance, :update_application_balance, command_key),
         {:ok, authorized} <- authorized_credit_memo(tenant, credit_memo, opts),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, payload, accepted_base} <-
           action_payload(
             mutation_context,
             authorized,
             :update_application_balance,
             action,
             event_key
           ),
         {:ok, base_applications, desired_applications} <-
           CreditApplications.accepted_application_state(
             mutation_context,
             event_key,
             authorized,
             action,
             normalized_change
           ),
         payload = CreditBalance.apply_allocations(payload, desired_applications),
         actor_event =
           actor_event(
             action,
             :update_application_balance,
             command_key,
             event_key,
             authorized.id,
             mutation_context,
             accepted_base
           ),
         event_opts =
           CreditApplications.credit_memo_application_opts(
             mutation_context,
             action,
             payload,
             base_applications,
             desired_applications,
             opts
           ),
         {:ok, result} <- bind_and_run_actor_event(tenant, payload, actor_event, event_opts),
         {:ok, updated} <-
           Procurement.get_canonical_credit_memo(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      {:context, true} -> {:error, :credit_memo_provenance_context_conflict}
      {:tenant, false} -> {:error, :tenant_mismatch}
      nil -> {:error, :credit_memo_action_identity_mismatch}
      :error -> {:error, :credit_memo_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :credit_memo_action_identity_mismatch}
    end
  end

  defp authorized_credit_memo(tenant, credit_memo, opts) do
    with {:ok, authorized} <-
           Procurement.get_canonical_credit_memo(credit_memo.id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ),
         true <-
           UpdatePayload.credit_memo_locator(credit_memo) ==
             UpdatePayload.credit_memo_locator(authorized) do
      {:ok, authorized}
    else
      false -> {:error, :resource_update_target_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp action_context(opts, provenance, semantic_action, command_key) do
    with {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, route_action} <- Keyword.fetch(provenance, :action),
         :ok <- validate_route_action(route_action, semantic_action),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :credit_memo,
             Keyword.get(opts, :actor),
             surface,
             route_action,
             command_key,
             provenance
           ) do
      {:ok, route_action, mutation_context}
    else
      :error -> {:error, :credit_memo_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp validate_route_action(action, action), do: :ok
  defp validate_route_action(:post, action) when action in [:submit, :approve], do: :ok
  defp validate_route_action(:bulk_void, :void), do: :ok

  defp validate_route_action(action, :update_application_balance)
       when action in [:apply, :unapply],
       do: :ok

  defp validate_route_action(_route_action, _semantic_action),
    do: {:error, :credit_memo_action_identity_mismatch}

  defp prepare_action_event(
         mutation_context,
         credit_memo,
         action,
         route_action,
         command_key,
         event_key
       ) do
    with {:ok, payload, accepted_base} <-
           action_payload(mutation_context, credit_memo, action, route_action, event_key) do
      {:ok, payload,
       actor_event(
         route_action,
         action,
         command_key,
         event_key,
         credit_memo.id,
         mutation_context,
         accepted_base
       )}
    end
  end

  defp actor_event(
         route_action,
         semantic_action,
         command_key,
         event_key,
         target_document_id,
         mutation_context,
         accepted_base
       ) do
    %{
      route_action: route_action,
      command_action: :update,
      semantic_action: semantic_action,
      command_key: command_key,
      event_key: event_key,
      target_document_id: target_document_id,
      mutation_context: mutation_context,
      accepted_base: accepted_base
    }
  end

  defp action_payload(context, credit_memo, action, _route_action, event_key) do
    with :ok <- validate_stored_semantic_action(context, event_key, credit_memo.id, action),
         {:ok, payload, accepted_base} <-
           UpdatePayload.accepted_update_payload(
             %{id: context.tenant_id},
             credit_memo.id,
             %{},
             context,
             event_key
           ) do
      payload =
        if action in [:void, :delete],
          do: CreditBalance.apply_allocations(payload, []),
          else: payload

      {:ok, payload, accepted_base}
    end
  end

  defp validate_stored_semantic_action(context, event_key, document_id, action) do
    case ResourcePropagation.accepted_actor_mutation(
           CreditMemoSpec,
           context.tenant_id,
           context,
           event_key
         ) do
      {_group,
       %CanonicalMutation{
         document_id: ^document_id,
         command: %{"semantic_action" => stored_action}
       }} ->
        if stored_action == Atom.to_string(action),
          do: :ok,
          else: {:error, :credit_memo_action_identity_mismatch}

      {_group, %CanonicalMutation{document_id: other_id}} when other_id != document_id ->
        {:error, :resource_update_target_mismatch}

      {_group, %CanonicalMutation{}} ->
        {:error, :credit_memo_action_identity_mismatch}

      nil ->
        :ok
    end
  end

  defp run_post_command(tenant, credit_memo, mutation_context, command_key, opts) do
    submit_key = command_key <> ":submit"

    submit_result =
      with {:ok, authorized} <- authorized_credit_memo(tenant, credit_memo, opts),
           {:ok, payload, actor_event} <-
             prepare_action_event(
               mutation_context,
               authorized,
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

  defp run_post_approval(tenant, document_id, mutation_context, command_key, opts) do
    actor = Keyword.get(opts, :actor)
    approve_key = command_key <> ":approve"

    approve_result =
      with {:ok, submitted} <-
             Procurement.get_canonical_credit_memo(document_id,
               tenant: tenant.id,
               actor: actor
             ),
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
             Procurement.get_canonical_credit_memo(approved_result.document_id,
               tenant: tenant.id,
               actor: actor
             ),
           {:ok, _group} <- CreditMemoSpec.writer().finalize_group(mutation_context, :committed) do
        {:ok, approved}
      end

    case approve_result do
      {:ok, _approved} = result -> result
      {:error, reason} -> finalize_command_error(mutation_context, :partial, reason)
    end
  end

  defp finalize_command_error(context, status, reason) do
    case CreditMemoSpec.writer().finalize_group(context, status) do
      {:ok, group} -> {:error, {:credit_memo_post_command_terminal, group.status, reason}}
      {:error, :mutation_group_not_found} -> {:error, reason}
      {:error, :mutation_group_status_conflict} -> {:error, reason}
      {:error, finalize_reason} -> {:error, finalize_reason}
    end
  end

  defp prepare_bulk_targets(tenant, credit_memos, command_key, mutation_context, opts) do
    credit_memos
    |> Enum.with_index(1)
    |> Enum.map(fn {credit_memo, target_ordinal} ->
      event_key = "#{command_key}:target:#{target_ordinal}:#{credit_memo.id}"

      result =
        with {:tenant, true} <- {:tenant, credit_memo.tenant_id == tenant.id},
             {:ok, authorized} <- authorized_credit_memo(tenant, credit_memo, opts),
             {:ok, payload, actor_event} <-
               prepare_action_event(
                 mutation_context,
                 authorized,
                 :void,
                 :bulk_void,
                 command_key,
                 event_key
               ) do
          {:ok, authorized, payload, actor_event}
        else
          {:tenant, false} -> {:error, :tenant_mismatch}
          {:error, _reason} = error -> error
        end

      %{
        target_id: credit_memo.id,
        target_ordinal: target_ordinal,
        event_key: event_key,
        prepared: result
      }
    end)
  end

  defp run_bulk_targets(tenant, prepared, opts) do
    Enum.map(prepared, fn
      %{
        event_key: event_key,
        prepared: {:ok, credit_memo, payload, actor_event}
      } = target ->
        result =
          with {:ok, event_opts} <-
                 CreditApplications.lifecycle_application_opts(
                   tenant,
                   credit_memo,
                   :void,
                   :bulk_void,
                   event_key,
                   payload,
                   actor_event.mutation_context,
                   opts
                 ) do
            bind_and_run_actor_event(
              tenant,
              payload,
              actor_event,
              Keyword.put(event_opts, :finalize_mutation_group?, false)
            )
          end

        target |> Map.delete(:prepared) |> Map.put(:result, result)

      %{prepared: {:error, reason}} = target ->
        target |> Map.delete(:prepared) |> Map.put(:result, {:error, reason})
    end)
  end

  defp process_actor_command(tenant, params, provenance, opts)
       when is_map(params) and is_list(provenance) do
    with {:context, false} <-
           {:context,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:ok, action} <- Keyword.fetch(provenance, :action),
         {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, target_document_id} <- UpdatePayload.actor_command_target(action, provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :credit_memo,
             Keyword.get(opts, :actor),
             surface,
             action,
             command_key,
             provenance
           ),
         {:ok, payload, accepted_base} <-
           actor_payload(
             tenant,
             params,
             action,
             surface,
             command_key,
             target_document_id,
             mutation_context
           ),
         :ok <- UpdatePayload.validate_api_customer_reference(surface, payload),
         actor_event = %{
           route_action: action,
           command_action: action,
           semantic_action: nil,
           command_key: command_key,
           event_key: command_key,
           target_document_id: target_document_id,
           mutation_context: mutation_context,
           accepted_base: accepted_base
         },
         {:ok, result} <- run_actor_event(tenant, payload, actor_event, opts) do
      {:ok, result}
    else
      {:context, true} -> {:error, :credit_memo_provenance_context_conflict}
      :error -> {:error, :credit_memo_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :credit_memo_action_identity_mismatch}
    end
  end

  defp process_actor_command(_tenant, _params, _provenance, _opts),
    do: {:error, :credit_memo_actor_provenance_required}

  defp actor_payload(
         tenant,
         params,
         :create,
         surface,
         command_key,
         nil,
         _mutation_context
       ) do
    payload =
      params
      |> UpdatePayload.put_source_identity(surface, command_key)
      |> Map.put("connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
      |> CreditBalance.open()

    {:ok, payload, nil}
  end

  defp actor_payload(
         tenant,
         params,
         :update,
         _surface,
         command_key,
         target_document_id,
         mutation_context
       ) do
    UpdatePayload.accepted_update_payload(
      tenant,
      target_document_id,
      params,
      mutation_context,
      command_key
    )
  end

  defp run_actor_event(
         tenant,
         payload,
         %{command_action: :create} = actor_event,
         opts
       ) do
    case provenance_event_context(
           actor_event.mutation_context,
           payload,
           actor_event.event_key,
           nil
         ) do
      {:ok, %MutationEventContext{expected_base_version_id: nil} = mutation_event} ->
        run_actor_event_with_context(tenant, payload, actor_event, mutation_event, opts)

      {:ok, %MutationEventContext{}} ->
        {:error, :credit_memo_create_locator_conflict}

      {:error, {:resource_document_type_transition_required, _legacy_type, @document_type}} ->
        {:error, :credit_memo_create_locator_conflict}

      {:error, _reason} = error ->
        error
    end
  end

  defp run_actor_event(
         tenant,
         payload,
         %{command_action: :update} = actor_event,
         opts
       ) do
    bind_and_run_actor_event(tenant, payload, actor_event, opts)
  end

  defp bind_and_run_actor_event(tenant, payload, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :credit_memo,
           tenant.id,
           payload,
           actor_event.target_document_id
         ) do
      {:ok, %{base: base}} ->
        with :ok <- validate_binding_base(actor_event.accepted_base, base) do
          run_bound_actor_event(tenant, payload, actor_event, opts)
        end

      {:transition_required, _binding} ->
        transition_and_run_actor_event(tenant, payload, actor_event, opts)

      {:error, _reason} = error ->
        error
    end
  end

  defp transition_and_run_actor_event(tenant, payload, actor_event, opts) do
    ResourceWriter.with_transition_transaction(opts, fn transaction_opts ->
      run_after_transition_binding(tenant, payload, actor_event, transaction_opts)
    end)
  end

  defp run_after_transition_binding(tenant, payload, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :credit_memo,
           tenant.id,
           payload,
           actor_event.target_document_id
         ) do
      {:ok, %{base: base}} ->
        with :ok <- validate_binding_base(actor_event.accepted_base, base) do
          run_bound_actor_event(tenant, payload, actor_event, opts)
        end

      {:transition_required, %{from_document_type: legacy_type}} ->
        transition_legacy_head(tenant, payload, legacy_type, actor_event, opts)

      {:error, _reason} = error ->
        error
    end
  end

  defp transition_legacy_head(tenant, payload, legacy_type, actor_event, opts) do
    transition_key = "#{actor_event.event_key}:document-type-transition"

    with {:ok, transition_event} <-
           DocumentTypeTransition.event_context(
             actor_event.mutation_context,
             actor_event.target_document_id,
             legacy_type,
             transition_key
           ),
         :ok <- MutationEventContext.validate_base(actor_event.accepted_base, transition_event),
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
      actor_event = %{
        actor_event
        | accepted_base: UpdatePayload.base_reference(transition_version)
      }

      run_bound_actor_event(tenant, payload, actor_event, opts)
    end
  end

  defp run_bound_actor_event(tenant, payload, actor_event, opts) do
    with {:ok, mutation_event} <-
           provenance_event_context(
             actor_event.mutation_context,
             payload,
             actor_event.event_key,
             actor_event.target_document_id
           ),
         :ok <- MutationEventContext.validate_base(actor_event.accepted_base, mutation_event) do
      run_actor_event_with_context(tenant, payload, actor_event, mutation_event, opts)
    end
  end

  defp run_actor_event_with_context(tenant, payload, actor_event, mutation_event, opts) do
    with {:ok, companion_opts} <- source_link_companion_opts(actor_event, payload) do
      opts =
        opts
        |> Keyword.merge(
          command_action: actor_event.command_action,
          default_connection?: false,
          mutation_context: actor_event.mutation_context,
          mutation_event: mutation_event,
          quarantine?: false
        )
        |> Keyword.merge(companion_opts)

      opts =
        if actor_event.semantic_action,
          do: Keyword.put(opts, :semantic_action, actor_event.semantic_action),
          else: opts

      ReactorHelpers.process_with_reactor(
        CreditMemoReactor,
        tenant,
        payload,
        "inbound.credit_memo",
        opts
      )
    end
  end

  defp source_link_companion_opts(
         %{command_action: :create, mutation_context: context},
         payload
       ) do
    case CreditMemoSourceLink.new(context, payload) do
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

  defp source_link_companion_opts(_actor_event, _payload), do: {:ok, []}

  defp provenance_event_context(context, payload, event_key, target_document_id) do
    ResourcePropagation.event_context(:credit_memo, context, payload, event_key,
      target_document_id: target_document_id
    )
  rescue
    Ecto.MultipleResultsError -> {:error, :resource_update_target_ambiguous}
    ArgumentError -> {:error, :resource_update_target_ambiguous}
  end

  defp validate_binding_base(%{retry?: true}, _base), do: :ok

  defp validate_binding_base(expected, base) do
    if expected.version_id == base.id and
         expected.content_hash == StoredIntegrity.content_hash(base) do
      :ok
    else
      {:error, :stale_expected_base}
    end
  end
end
