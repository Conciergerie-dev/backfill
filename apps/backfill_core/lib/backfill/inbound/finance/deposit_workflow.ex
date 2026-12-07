# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.DepositWorkflow do
  @moduledoc """
  Canonical deposit ingestion workflow.
  """
  import Ecto.Query

  alias Backfill.Domains.Banking
  alias Backfill.Inbound.Finance.{DepositReactor, ReactorHelpers}
  alias Backfill.Platform.ConnectionDefaults

  alias Backfill.Provenance.{
    Digest,
    DocumentTypeTransition,
    InvoiceLineIdentity,
    MutationContext,
    MutationEventContext,
    ResourcePropagation,
    StoredIntegrity
  }

  alias Backfill.Provenance.Codecs.Deposit, as: DepositCodec
  alias Backfill.Provenance.ResourceWriter
  alias Backfill.Provenance.Specs.Deposit, as: DepositSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Deposit
  alias Backfill.TenantContext

  @document_type DepositSpec.document_type()
  @semantic_actions [:void, :delete]

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          DepositReactor,
          tenant,
          params,
          "inbound.deposit",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  def update(deposit, attrs, opts \\ []) do
    ReactorHelpers.update_document(deposit, attrs, @document_type, opts)
  end

  def void(deposit, opts \\ []) do
    ReactorHelpers.mutate_document(deposit, %{}, :void, opts)
  end

  def delete(deposit, opts \\ []) do
    ReactorHelpers.delete_or_void_document(deposit, @document_type, opts)
  end

  @doc "Runs one authenticated semantic Deposit action through the atomic writer."
  def perform_action(tenant, deposit, action, opts \\ [])

  def perform_action(tenant, %Deposit{} = deposit, action, opts)
      when action in @semantic_actions do
    target_document_id = deposit.id

    with {:provenance_context_conflict, false} <-
           {:provenance_context_conflict,
            Keyword.has_key?(opts, :mutation_context) or
              Keyword.has_key?(opts, :mutation_event)},
         {:tenant_match, true} <- {:tenant_match, deposit.tenant_id == tenant.id},
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         ^action <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, route_action, mutation_context} <-
           action_context(opts, provenance, action, command_key),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, payload, accepted_base} <-
           action_payload(mutation_context, deposit, action, route_action, event_key),
         actor_event =
           actor_event(
             route_action,
             action,
             command_key,
             event_key,
             deposit.id,
             mutation_context,
             accepted_base
           ),
         {:ok, result} <-
           bind_and_run_actor_event(tenant, payload, actor_event, opts),
         {:ok, updated} <-
           Banking.get_canonical_deposit(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      {:provenance_context_conflict, true} ->
        {:error, :deposit_provenance_context_conflict}

      {:tenant_match, false} ->
        {:error, :tenant_mismatch}

      :error ->
        {:error, :deposit_actor_provenance_required}

      {:error, _reason} = error ->
        error

      _identity_mismatch ->
        {:error, :deposit_action_identity_mismatch}
    end
  end

  def perform_action(_tenant, _deposit, _action, _opts),
    do: {:error, :deposit_action_invalid}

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
             :deposit,
             Keyword.get(opts, :actor),
             surface,
             action,
             command_key,
             actor_provenance
           ) do
      prepared_params =
        params
        |> put_source_identity(action, surface, command_key)
        |> force_create_lifecycle(action)
        |> put_connection_identity(action, surface, tenant)

      with {:ok, params} <-
             prepare_line_identities(
               tenant.id,
               prepared_params,
               target_document_id,
               command_key
             ) do
        process_actor_event(
          tenant,
          params,
          action,
          command_key,
          target_document_id,
          mutation_context,
          opts
        )
      end
    else
      true -> {:error, :deposit_provenance_context_conflict}
      :error -> {:error, :deposit_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp process_actor_command(_tenant, _params, _actor_provenance, _opts),
    do: {:error, :deposit_actor_provenance_required}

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
        {:error, :deposit_create_locator_conflict}

      {:error, {:resource_document_type_transition_required, _legacy_type, @document_type}} ->
        {:error, :deposit_create_locator_conflict}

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
           :deposit,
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
           :deposit,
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
      DepositReactor,
      tenant,
      params,
      "inbound.deposit",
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
    ResourcePropagation.event_context(:deposit, context, params, event_key,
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
             :deposit,
             Keyword.get(opts, :actor),
             surface,
             route_action,
             command_key,
             provenance
           ) do
      {:ok, route_action, mutation_context}
    else
      :error -> {:error, :deposit_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp validate_route_action(action, action), do: :ok

  defp validate_route_action(_route_action, _semantic_action),
    do: {:error, :deposit_action_identity_mismatch}

  defp action_payload(
         %MutationContext{} = context,
         deposit,
         action,
         route_action,
         event_key
       ) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        do_action_payload(context, deposit, action, route_action, event_key)
      end)
    end)
  end

  defp do_action_payload(context, deposit, action, route_action, event_key) do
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
      when document_id == deposit.id and stored_action == action_name ->
        {:ok, Map.put(payload, "deposit_id", deposit.source_id),
         %{
           version_id: mutation.expected_base_version_id,
           content_hash: mutation.expected_base_content_hash,
           retry?: true
         }}

      %CanonicalMutation{document_id: document_id} when document_id != deposit.id ->
        {:error, :resource_update_target_mismatch}

      %CanonicalMutation{} ->
        {:error, :deposit_action_identity_mismatch}

      nil ->
        build_action_payload(context.tenant_id, deposit, action, route_action)
    end
  end

  defp find_action_mutation(context, event_key) do
    event_scope = "#{context.idempotency_scope}:deposit"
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

  defp build_action_payload(tenant_id, deposit, action, route_action) do
    locator = %{
      "connection_id" => deposit.connection_id,
      "source_id" => deposit.source_id,
      "source_system" => deposit.source_system
    }

    with {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             tenant_id,
             deposit.id,
             ["finance.deposit", "deposit"]
           ),
         {:ok, head_locator} <- deposit_target_locator(head.payload),
         ^locator <- head_locator,
         :ok <- validate_action_state(head.payload, action, route_action) do
      payload =
        head.payload
        |> Map.put("deposit_id", deposit.source_id)
        |> Map.put("source_id", deposit.source_id)
        |> Map.put("source_system", deposit.source_system)
        |> Map.put("connection_id", deposit.connection_id)
        |> apply_action(action)

      {:ok, payload, base_reference(head)}
    else
      {:error, :stored_history_missing} -> {:error, :resource_head_missing}
      {:error, :deposit_action_state_invalid} = error -> error
      {:error, :resource_update_target_mismatch} = error -> error
      {:error, _integrity_reason} -> {:error, :resource_head_integrity_invalid}
      _locator_mismatch -> {:error, :resource_update_target_mismatch}
    end
  end

  defp deposit_target_locator(payload) do
    {:ok, payload |> DepositCodec.normalize_payload() |> DepositCodec.target_locator!()}
  rescue
    ArgumentError -> {:error, :resource_update_target_mismatch}
  end

  defp validate_action_state(payload, action, route_action) do
    status = Map.get(payload, "status")
    validate_action_status(status, action, route_action)
  end

  # These preflight rules mirror the Deposit Ash action guards. The Ash
  # actions remain the final transactional authority.
  defp validate_action_status(status, action, _route_action)
       when status in ["pending", :pending, "deposited", :deposited] and
              action in [:void, :delete],
       do: :ok

  defp validate_action_status(_status, _action, _route_action),
    do: {:error, :deposit_action_state_invalid}

  defp apply_action(payload, action) when action in [:void, :delete] do
    Map.put(payload, "status", "void")
  end

  defp base_reference(version) do
    %{
      version_id: version.id,
      content_hash: DepositCodec.content_hash(version),
      retry?: false
    }
  end

  defp validate_binding_base(nil, _base), do: :ok
  defp validate_binding_base(%{retry?: true}, _base), do: :ok

  defp validate_binding_base(expected, base) do
    if expected.version_id == base.id and
         expected.content_hash == DepositCodec.content_hash(base) do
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
      {:error, :deposit_create_target_not_allowed}
    else
      {:ok, nil}
    end
  end

  defp update_target(:update, actor_provenance) do
    case Keyword.fetch(actor_provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, target_document_id}

      _missing_or_invalid ->
        {:error, :deposit_update_target_required}
    end
  end

  defp update_target(_action, _actor_provenance),
    do: {:error, :deposit_actor_provenance_required}

  defp put_connection_identity(params, :create, surface, tenant)
       when surface in [:api, :mcp, :ui] do
    Map.put(params, "connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
  end

  defp put_connection_identity(params, _action, _surface, _tenant), do: params

  defp put_source_identity(params, :create, surface, command_key) do
    {_scope, source_digest} =
      Digest.idempotency("deposit-generated-source:#{surface}", command_key)

    source_id = "#{surface}-#{source_digest}"

    params
    |> Map.put("deposit_id", source_id)
    |> Map.put("source_id", source_id)
    |> Map.put("source_system", Atom.to_string(surface))
  end

  defp put_source_identity(params, :update, _surface, _command_key), do: params

  defp prepare_line_identities(tenant_id, params, target_document_id, command_key) do
    lines = Map.get(params, "line_items") || Map.get(params, "lines") || []

    with true <- is_list(lines),
         {:ok, existing} <- existing_line_identities(tenant_id, target_document_id),
         {:ok, prepared} <-
           Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
             # credo:disable-for-next-line Credo.Check.Refactor.Nesting
             case prepare_line_identity(line, existing, tenant_id, command_key) do
               {:ok, prepared_line} -> {:cont, {:ok, [prepared_line | acc]}}
               {:error, _reason} = error -> {:halt, error}
             end
           end),
         prepared = Enum.reverse(prepared),
         :ok <- validate_prepared_line_identities(prepared) do
      key = if Map.has_key?(params, "line_items"), do: "line_items", else: "lines"
      {:ok, Map.put(params, key, prepared)}
    else
      false -> {:error, :deposit_lines_invalid}
      {:error, _reason} = error -> error
    end
  end

  defp existing_line_identities(_tenant_id, nil), do: {:ok, %{}}

  defp existing_line_identities(tenant_id, target_document_id) do
    case StoredIntegrity.current_head(
           tenant_id,
           target_document_id,
           ["finance.deposit", "deposit"]
         ) do
      {:ok, %{version: version}} ->
        identities =
          version.payload
          |> Map.get("lines", Map.get(version.payload, "line_items", []))
          |> Enum.reduce(%{}, fn line, acc ->
            type = Map.get(line, "source_document_type")
            id = Map.get(line, "source_document_id")
            key = InvoiceLineIdentity.stable_key(line["line_key"], line["line_ref"])

            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if type in ["payment", "sales_receipt"] and is_binary(id) and is_binary(key) do
              Map.put(acc, {type, id}, key)
            else
              acc
            end
          end)

        {:ok, identities}

      {:error, :stored_history_missing} ->
        {:error, :resource_head_missing}

      {:error, _reason} ->
        {:error, :resource_head_integrity_invalid}
    end
  end

  defp prepare_line_identity(line, existing, tenant_id, command_key) when is_map(line) do
    line = Map.new(line, fn {key, value} -> {to_string(key), value} end)
    type = Map.get(line, "source_document_type") || "other"
    source_document_id = Map.get(line, "source_document_id")
    provided_key = InvoiceLineIdentity.stable_key(line["line_key"], line["line_ref"])

    case type do
      linked when linked in ["payment", "sales_receipt"] ->
        with {:ok, normalized_id} <- cast_line_uuid(source_document_id),
             existing_key = Map.get(existing, {linked, normalized_id}),
             :ok <- validate_existing_line_key(existing_key, provided_key) do
          line_key =
            existing_key || provided_key ||
              "deposit-" <>
                Digest.component("deposit-assignment-line", %{
                  "command_key" => command_key,
                  "source_document_id" => normalized_id,
                  "source_document_type" => linked,
                  "tenant_id" => tenant_id
                })

          {:ok,
           line
           |> Map.put("line_key", line_key)
           |> Map.put("source_document_id", normalized_id)}
        end

      "other" ->
        if is_binary(provided_key) and not InvoiceLineIdentity.unstable_ui_key?(provided_key) do
          {:ok, Map.put(line, "line_key", provided_key)}
        else
          {:error, :deposit_line_key_required}
        end

      _unsupported ->
        {:error, :deposit_source_document_type_invalid}
    end
  end

  defp prepare_line_identity(_line, _existing, _tenant_id, _command_key),
    do: {:error, :deposit_lines_invalid}

  defp validate_existing_line_key(nil, _provided), do: :ok
  defp validate_existing_line_key(existing, nil) when is_binary(existing), do: :ok
  defp validate_existing_line_key(key, key), do: :ok
  defp validate_existing_line_key(_existing, _provided), do: {:error, :deposit_line_key_changed}

  defp validate_prepared_line_identities(lines) do
    keys = Enum.map(lines, &Map.get(&1, "line_key"))

    assignments =
      lines
      |> Enum.filter(&(Map.get(&1, "source_document_type") in ["payment", "sales_receipt"]))
      |> Enum.map(&{Map.get(&1, "source_document_type"), Map.get(&1, "source_document_id")})

    cond do
      Enum.any?(keys, &(&1 in [nil, ""])) ->
        {:error, :deposit_line_key_required}

      length(keys) != MapSet.size(MapSet.new(keys)) ->
        {:error, :deposit_line_key_duplicate}

      length(assignments) != MapSet.size(MapSet.new(assignments)) ->
        {:error, :deposit_assignment_duplicate}

      true ->
        :ok
    end
  end

  defp cast_line_uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :deposit_source_document_id_invalid}
    end
  end

  defp cast_line_uuid(_value), do: {:error, :deposit_source_document_id_invalid}

  defp force_create_lifecycle(params, :create), do: Map.put_new(params, "status", "pending")

  defp force_create_lifecycle(params, _action), do: params
end
