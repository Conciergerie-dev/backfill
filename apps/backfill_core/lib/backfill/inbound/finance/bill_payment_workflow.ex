# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BillPaymentWorkflow do
  @moduledoc """
  Canonical BillPayment ingestion and authenticated ordinary-command workflow.

  Actor commands use the shared mutation-provenance writer and atomically reconcile
  VendorBill applications and balances. Context-free connector, quarantine, and
  matcher calls retain their registry-classified legacy disposition.
  """

  import Ecto.Query

  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.{BillPaymentReactor, ReactorHelpers}
  alias Backfill.Platform.ConnectionDefaults

  alias Backfill.Provenance.{
    BillPaymentApplication,
    BillPaymentCommandIdentity,
    Digest,
    DocumentTypeTransition,
    MutationContext,
    MutationEventContext,
    ResourcePropagation,
    StoredIntegrity
  }

  alias Backfill.Provenance.Codecs.BillPayment, as: BillPaymentCodec
  alias Backfill.Provenance.ResourceWriter
  alias Backfill.Provenance.Specs.BillPayment, as: BillPaymentSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup, TenantConnection}
  alias Backfill.Resources.Finance.{BillPayment, Vendor, VendorBill}
  alias Backfill.TenantContext

  @document_type BillPaymentSpec.document_type()
  @legacy_document_type "bill_payment"

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          BillPaymentReactor,
          tenant,
          params,
          "inbound.bill_payment",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  @doc """
  Retains the context-free update path for registry-classified nonordinary hosts.

  Authenticated REST and LiveView commands call `process/3` with
  `:actor_provenance` instead.
  """
  def update(%BillPayment{} = bill_payment, attrs, opts \\ []) do
    ReactorHelpers.update_document(bill_payment, attrs, @legacy_document_type, opts)
  end

  @doc "Retains the context-free tombstone path for classified nonordinary hosts."
  def delete(%BillPayment{} = bill_payment, opts \\ []) do
    ReactorHelpers.delete_or_void_document(bill_payment, @legacy_document_type, opts)
  end

  @doc """
  Voids one authorized BillPayment through the registered writer.

  `:delete` has a distinct command identity but the product effect is the same as
  `:void`: the document is retained, receives a tombstone version, and all active
  VendorBill applications are withdrawn atomically.
  """
  def delete(tenant, bill_payment, action, opts \\ [])

  def delete(tenant, %BillPayment{} = bill_payment, action, opts)
      when action in [:void, :delete] and is_list(opts) do
    target_document_id = bill_payment.id

    with false <-
           Keyword.has_key?(opts, :mutation_context) or
             Keyword.has_key?(opts, :mutation_event),
         true <- bill_payment.tenant_id == tenant.id,
         {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         ^action <- Keyword.get(provenance, :action),
         ^target_document_id <- Keyword.get(provenance, :target_document_id),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :bill_payment,
             Keyword.get(opts, :actor),
             Keyword.get(provenance, :surface),
             action,
             command_key,
             provenance
           ),
         event_key = Keyword.get(provenance, :event_idempotency_key, command_key),
         {:ok, payload, accepted_base} <-
           action_payload(mutation_context, bill_payment, action, event_key),
         actor_event = %{
           route_action: action,
           command_action: :update,
           semantic_action: action,
           event_key: event_key,
           target_document_id: bill_payment.id,
           mutation_context: mutation_context,
           accepted_base: accepted_base
         },
         {:ok, result} <- bind_and_run_actor_event(tenant, payload, actor_event, opts),
         {:ok, updated} <-
           Procurement.get_canonical_bill_payment(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      true -> {:error, :bill_payment_provenance_context_conflict}
      false -> {:error, :tenant_mismatch}
      nil -> {:error, :bill_payment_action_identity_mismatch}
      :error -> {:error, :bill_payment_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :bill_payment_action_identity_mismatch}
    end
  end

  def delete(_tenant, _bill_payment, _action, _opts),
    do: {:error, :bill_payment_action_invalid}

  defp process_actor_command(tenant, params, provenance, opts)
       when is_map(params) and is_list(provenance) do
    with false <-
           Keyword.has_key?(opts, :mutation_context) or
             Keyword.has_key?(opts, :mutation_event),
         {:ok, route_action} <- Keyword.fetch(provenance, :action),
         {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, command_action, target_document_id} <-
           actor_command_target(route_action, provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :bill_payment,
             Keyword.get(opts, :actor),
             surface,
             route_action,
             command_key,
             provenance
           ),
         params <-
           params
           |> stringify_map()
           |> put_source_identity(command_action, surface, command_key)
           |> put_connection_identity(command_action, surface, tenant)
           |> put_accepted_payment_date(mutation_context),
         {:ok, params} <-
           prepare_command_entities(
             tenant.id,
             params,
             mutation_context,
             command_action,
             target_document_id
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
      true -> {:error, :bill_payment_provenance_context_conflict}
      nil -> {:error, :bill_payment_action_identity_mismatch}
      :error -> {:error, :bill_payment_actor_provenance_required}
      {:error, _reason} = error -> error
      _mismatch -> {:error, :bill_payment_action_identity_mismatch}
    end
  end

  defp process_actor_command(_tenant, _params, _provenance, _opts),
    do: {:error, :bill_payment_actor_provenance_required}

  defp run_actor_command(tenant, params, %{command_action: :create} = actor_event, opts) do
    case provenance_event_context(
           actor_event.mutation_context,
           params,
           actor_event.event_key,
           nil
         ) do
      {:ok, %MutationEventContext{expected_base_version_id: nil} = event} ->
        run_actor_event_with_context(tenant, params, actor_event, event, opts)

      {:ok, %MutationEventContext{}} ->
        {:error, :bill_payment_create_locator_conflict}

      {:error, {:resource_document_type_transition_required, _legacy, @document_type}} ->
        {:error, :bill_payment_create_locator_conflict}

      {:error, _reason} = error ->
        error
    end
  end

  defp run_actor_command(tenant, params, %{command_action: :update} = actor_event, opts) do
    bind_and_run_actor_event(tenant, params, actor_event, opts)
  end

  defp bind_and_run_actor_event(tenant, params, actor_event, opts) do
    case ResourcePropagation.bind_update_target(
           :bill_payment,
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
           :bill_payment,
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
    with :ok <- validate_event_base(actor_event.accepted_base, mutation_event) do
      companion =
        BillPaymentApplication.new(
          actor_event.mutation_context,
          actor_event.route_action,
          actor_event.command_action,
          params,
          opts
        )

      reactor_opts =
        opts
        |> Keyword.delete(:bill_payment_application_fault)
        |> Keyword.merge(
          atomic_companion: companion,
          atomic_companion_evidence: companion.source_evidence,
          command_action: actor_event.command_action,
          default_connection?: false,
          mutation_context: actor_event.mutation_context,
          mutation_event: mutation_event,
          quarantine?: false
        )

      reactor_opts =
        if actor_event.semantic_action,
          do: Keyword.put(reactor_opts, :semantic_action, actor_event.semantic_action),
          else: reactor_opts

      ReactorHelpers.process_with_reactor(
        BillPaymentReactor,
        tenant,
        params,
        "inbound.bill_payment",
        reactor_opts
      )
    end
  end

  defp provenance_event_context(context, params, event_key, target_document_id) do
    ResourcePropagation.event_context(:bill_payment, context, params, event_key,
      target_document_id: target_document_id
    )
  rescue
    Ecto.MultipleResultsError -> {:error, :resource_update_target_ambiguous}
    ArgumentError -> {:error, :resource_update_target_ambiguous}
  end

  defp action_payload(%MutationContext{} = context, bill_payment, action, event_key) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        context
        |> find_action_mutation(event_key)
        |> action_payload_from_mutation(context.tenant_id, bill_payment, action)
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
         %BillPayment{id: document_id, source_id: source_id},
         action
       ) do
    if semantic_action == Atom.to_string(action) do
      {:ok,
       payload
       |> Map.put("payment_id", source_id)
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
         %BillPayment{},
         _action
       ),
       do: {:error, :resource_update_target_mismatch}

  defp action_payload_from_mutation(nil, tenant_id, %BillPayment{} = bill_payment, action),
    do: build_action_payload(tenant_id, bill_payment, action)

  defp build_action_payload(tenant_id, bill_payment, action)
       when action in [:void, :delete] do
    locator = bill_payment_locator(bill_payment)

    with {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             tenant_id,
             bill_payment.id,
             [@document_type, @legacy_document_type]
           ),
         ^locator <- bill_payment_locator(head.payload),
         :ok <- validate_action_state(action, Map.get(head.payload, "status")) do
      allocations = Map.get(head.payload, "allocations", [])

      metadata =
        head.payload
        |> Map.get("metadata", %{})
        |> Map.put(
          "tombstone",
          %{
            "previous_allocation_ids" => Enum.map(allocations, & &1["allocation_id"]),
            "semantic_action" => Atom.to_string(action)
          }
        )

      payload =
        head.payload
        |> Map.put("payment_id", bill_payment.source_id)
        |> Map.put("source_id", bill_payment.source_id)
        |> Map.put("source_system", bill_payment.source_system)
        |> Map.put("connection_id", bill_payment.connection_id)
        |> Map.put("status", "void")
        |> Map.put("approval_status", "void")
        |> Map.put("allocations", [])
        |> Map.put("metadata", metadata)
        |> Map.delete("bill_id")

      {:ok, payload, base_reference(head)}
    else
      {:error, :stored_history_missing} -> {:error, :resource_head_missing}
      {:error, :bill_payment_action_state_invalid} = error -> error
      {:error, _integrity_reason} -> {:error, :resource_head_integrity_invalid}
      _locator_mismatch -> {:error, :resource_update_target_mismatch}
    end
  end

  defp validate_action_state(action, status)
       when action in [:void, :delete] and status in ["void", :void],
       do: {:error, :bill_payment_action_state_invalid}

  defp validate_action_state(action, _status) when action in [:void, :delete], do: :ok

  defp find_action_mutation(context, event_key) do
    event_scope = "#{context.idempotency_scope}:bill_payment"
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

  defp prepare_command_entities(tenant_id, params, context, action, target_document_id) do
    Repo.with_tenant(tenant_id, fn ->
      with {:ok, bound_params} <-
             bind_update_locator(tenant_id, action, target_document_id, params) do
        prepare_command_entities_in_tenant(tenant_id, bound_params, context, target_document_id)
      end
    end)
  rescue
    Ecto.Query.CastError -> {:error, :bill_payment_connection_invalid}
  end

  defp prepare_command_entities_in_tenant(tenant_id, params, context, target_document_id) do
    with :ok <- validate_connection(tenant_id, Map.get(params, "connection_id")),
         {:ok, vendor} <- resolve_vendor(tenant_id, params, Map.get(params, "vendor_id")),
         {:ok, allocations} <- allocation_inputs(params),
         {:ok, existing_allocation_ids} <-
           existing_allocation_ids(tenant_id, target_document_id),
         {:ok, prepared} <-
           prepare_allocation_inputs(
             tenant_id,
             params,
             allocations,
             existing_allocation_ids,
             context
           ),
         :ok <- validate_allocation_vendors(prepared, vendor),
         {:ok, header_bill_id} <-
           resolve_header_bill(tenant_id, params, prepared, vendor),
         :ok <- validate_unique_bill_allocations(prepared) do
      payload =
        params
        |> Map.put("vendor_id", to_string(vendor.id))
        |> Map.put("allocations", Enum.map(prepared, & &1.allocation))
        |> maybe_put_header_bill(header_bill_id)

      {:ok, payload}
    end
  end

  defp validate_connection(tenant_id, connection_id) when is_binary(connection_id) do
    if Ecto.UUID.cast(connection_id) == :error do
      {:error, :bill_payment_connection_invalid}
    else
      TenantConnection
      |> where(
        [connection],
        connection.tenant_id == ^tenant_id and connection.id == ^connection_id
      )
      |> Repo.one()
      |> case do
        %TenantConnection{} -> :ok
        nil -> {:error, :bill_payment_connection_invalid}
      end
    end
  end

  defp validate_connection(_tenant_id, nil), do: :ok

  defp validate_connection(_tenant_id, _connection_id),
    do: {:error, :bill_payment_connection_invalid}

  defp bind_update_locator(_tenant_id, :create, nil, params), do: {:ok, params}

  defp bind_update_locator(tenant_id, :update, target_document_id, params) do
    case BillPaymentSpec.adapter().get_document(tenant_id, target_document_id) do
      %BillPayment{} = bill_payment ->
        expected = bill_payment_locator(bill_payment)
        observed = bill_payment_locator(params)

        if observed == expected do
          {:ok,
           params
           |> Map.put("payment_id", bill_payment.source_id)
           |> Map.put("source_id", bill_payment.source_id)
           |> Map.put("source_system", bill_payment.source_system)
           |> Map.put("connection_id", bill_payment.connection_id)}
        else
          {:error, :resource_update_target_mismatch}
        end

      nil ->
        {:error, :resource_update_target_missing}
    end
  end

  defp resolve_vendor(_tenant_id, _params, reference)
       when not is_binary(reference) or reference == "",
       do: {:error, :bill_payment_vendor_dependency_missing}

  defp resolve_vendor(tenant_id, params, reference) do
    Vendor
    |> entity_reference_query(tenant_id, params, reference)
    |> Repo.all()
    |> case do
      [vendor] -> {:ok, vendor}
      [] -> {:error, :bill_payment_vendor_dependency_missing}
      _duplicates -> {:error, :bill_payment_vendor_dependency_ambiguous}
    end
  end

  defp allocation_inputs(params) do
    case Map.get(params, "allocations", []) do
      allocations when is_list(allocations) and allocations != [] ->
        {:ok, allocations}

      [] ->
        case Map.get(params, "bill_id") do
          bill_id when is_binary(bill_id) and bill_id != "" ->
            {:ok, [%{"bill_id" => bill_id, "amount" => Map.get(params, "amount")}]}

          _none ->
            {:ok, []}
        end

      _invalid ->
        {:error, :bill_payment_allocation_invalid}
    end
  end

  defp prepare_allocation_inputs(
         tenant_id,
         params,
         allocations,
         existing_allocation_ids,
         context
       ) do
    allocations
    |> Enum.reduce_while(
      {:ok, []},
      &prepare_allocation_input(
        &1,
        &2,
        tenant_id,
        params,
        existing_allocation_ids,
        context
      )
    )
    |> case do
      {:ok, prepared} ->
        {:ok, Enum.sort_by(prepared, & &1.allocation["allocation_id"])}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp prepare_allocation_input(
         allocation,
         {:ok, prepared},
         tenant_id,
         params,
         existing_allocation_ids,
         context
       ) do
    allocation = stringify_map(allocation)
    bill_ref = Map.get(allocation, "bill_id")

    case resolve_vendor_bill(tenant_id, params, bill_ref) do
      {:ok, vendor_bill} ->
        existing_id = Map.get(existing_allocation_ids, to_string(vendor_bill.id))

        case stable_allocation_id(
               Map.get(allocation, "allocation_id"),
               existing_id,
               context,
               tenant_id,
               vendor_bill.id
             ) do
          {:ok, allocation_id} ->
            exact =
              allocation
              |> Map.put("allocation_id", allocation_id)
              |> Map.put("bill_id", to_string(vendor_bill.id))

            prepared_allocation = %{
              allocation: exact,
              vendor_bill: vendor_bill,
              vendor_bill_id: vendor_bill.id
            }

            {:cont, {:ok, [prepared_allocation | prepared]}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end

      {:error, reason} ->
        {:halt, {:error, reason}}
    end
  end

  defp existing_allocation_ids(_tenant_id, nil), do: {:ok, %{}}

  defp existing_allocation_ids(tenant_id, target_document_id) do
    case StoredIntegrity.current_head(
           tenant_id,
           target_document_id,
           [@document_type, @legacy_document_type]
         ) do
      {:ok, %{version: head}} ->
        index_existing_allocation_ids(head.payload)

      {:error, :stored_history_missing} ->
        {:error, :resource_update_target_missing}

      {:error, _integrity_reason} ->
        {:error, :resource_head_integrity_invalid}
    end
  end

  defp index_existing_allocation_ids(payload) do
    payload
    |> BillPaymentCodec.normalize_payload()
    |> Map.get("allocations", [])
    |> Enum.reduce_while({:ok, %{}}, fn allocation, {:ok, identities} ->
      bill_id = Map.get(allocation, "bill_id")
      allocation_id = Map.get(allocation, "allocation_id")

      cond do
        bill_id in [nil, ""] or allocation_id in [nil, ""] ->
          {:halt, {:error, :bill_payment_base_allocation_identity_required}}

        Map.has_key?(identities, bill_id) ->
          {:halt, {:error, :bill_payment_base_allocation_identity_ambiguous}}

        true ->
          {:cont, {:ok, Map.put(identities, bill_id, allocation_id)}}
      end
    end)
  end

  defp stable_allocation_id(provided, existing, _context, _tenant_id, _vendor_bill_id)
       when is_binary(provided) and provided != "" and provided == existing,
       do: {:ok, provided}

  defp stable_allocation_id(provided, nil, _context, _tenant_id, _vendor_bill_id)
       when is_binary(provided) and provided != "",
       do: {:ok, provided}

  defp stable_allocation_id(provided, existing, _context, _tenant_id, _vendor_bill_id)
       when is_binary(provided) and provided != "" and is_binary(existing),
       do: {:error, :bill_payment_allocation_identity_conflict}

  defp stable_allocation_id(_missing, existing, _context, _tenant_id, _vendor_bill_id)
       when is_binary(existing) and existing != "",
       do: {:ok, existing}

  defp stable_allocation_id(_missing, nil, context, tenant_id, vendor_bill_id),
    do: {:ok, deterministic_allocation_id(context, tenant_id, vendor_bill_id)}

  defp resolve_header_bill(tenant_id, params, prepared, vendor) do
    case Map.get(params, "bill_id") do
      bill_ref when is_binary(bill_ref) and bill_ref != "" ->
        with {:ok, vendor_bill} <- resolve_vendor_bill(tenant_id, params, bill_ref),
             :ok <- validate_vendor_bill_vendor(vendor_bill, vendor),
             true <-
               prepared == [] or
                 Enum.all?(prepared, &(&1.vendor_bill_id == vendor_bill.id)) do
          {:ok, to_string(vendor_bill.id)}
        else
          false -> {:error, :bill_payment_allocation_bill_conflict}
          {:error, _reason} = error -> error
        end

      _none ->
        case Enum.uniq_by(prepared, & &1.vendor_bill_id) do
          [%{vendor_bill_id: vendor_bill_id}] -> {:ok, to_string(vendor_bill_id)}
          _none_or_multiple -> {:ok, nil}
        end
    end
  end

  defp resolve_vendor_bill(_tenant_id, _params, reference)
       when not is_binary(reference) or reference == "",
       do: {:error, :bill_payment_vendor_bill_dependency_missing}

  defp resolve_vendor_bill(tenant_id, params, reference) do
    VendorBill
    |> entity_reference_query(tenant_id, params, reference)
    |> Repo.all()
    |> case do
      [vendor_bill] -> {:ok, vendor_bill}
      [] -> {:error, :bill_payment_vendor_bill_dependency_missing}
      _duplicates -> {:error, :bill_payment_vendor_bill_dependency_ambiguous}
    end
  end

  defp entity_reference_query(resource, tenant_id, params, reference) do
    if Ecto.UUID.cast(reference) != :error do
      where(resource, [entity], entity.tenant_id == ^tenant_id and entity.id == ^reference)
    else
      resource
      |> where(
        [entity],
        entity.tenant_id == ^tenant_id and
          entity.source_system == ^Map.get(params, "source_system") and
          entity.source_id == ^reference
      )
      |> entity_connection(Map.get(params, "connection_id"))
    end
  end

  defp validate_allocation_vendors(prepared, vendor) do
    prepared
    |> Enum.reduce_while(:ok, fn %{vendor_bill: vendor_bill}, :ok ->
      case validate_vendor_bill_vendor(vendor_bill, vendor) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp validate_vendor_bill_vendor(vendor_bill, vendor) do
    if to_string(vendor_bill.vendor_id) in [to_string(vendor.id), vendor.source_id] do
      :ok
    else
      {:error, :bill_payment_vendor_bill_vendor_mismatch}
    end
  end

  defp validate_unique_bill_allocations(prepared) do
    bill_ids = Enum.map(prepared, & &1.vendor_bill_id)

    if length(bill_ids) == MapSet.size(MapSet.new(bill_ids)) do
      :ok
    else
      {:error, :bill_payment_allocation_bill_duplicate}
    end
  end

  defp deterministic_allocation_id(context, tenant_id, vendor_bill_id) do
    {_scope, command_key_hash} =
      Digest.idempotency(context.idempotency_scope, context.idempotency_key)

    digest =
      Digest.component("bill-payment-allocation-id", %{
        "command_key_hash" => command_key_hash,
        "tenant_id" => tenant_id,
        "vendor_bill_id" => to_string(vendor_bill_id)
      })

    "cmd-#{digest}"
  end

  defp maybe_put_header_bill(params, nil), do: Map.delete(params, "bill_id")
  defp maybe_put_header_bill(params, bill_id), do: Map.put(params, "bill_id", bill_id)

  defp actor_command_target(:create, provenance) do
    if Keyword.has_key?(provenance, :target_document_id) do
      {:error, :bill_payment_create_target_not_allowed}
    else
      {:ok, :create, nil}
    end
  end

  defp actor_command_target(:update, provenance) do
    case Keyword.fetch(provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, :update, target_document_id}

      _missing_or_invalid ->
        {:error, :bill_payment_update_target_required}
    end
  end

  defp actor_command_target(_action, _provenance),
    do: {:error, :bill_payment_action_identity_mismatch}

  defp put_source_identity(params, :create, surface, command_key) do
    source_id =
      Map.get(params, "payment_id") || Map.get(params, "source_id") ||
        BillPaymentCommandIdentity.generated_source_id(surface, command_key)

    params
    |> Map.put("payment_id", source_id)
    |> Map.put("source_id", source_id)
    |> Map.put("source_system", Atom.to_string(surface))
  end

  defp put_source_identity(params, :update, _surface, _command_key), do: params

  defp put_connection_identity(params, :create, :mcp, tenant) do
    Map.put(params, "connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
  end

  defp put_connection_identity(params, :create, _surface, tenant) do
    case Map.get(params, "connection_id") do
      connection_id when is_binary(connection_id) and connection_id != "" ->
        params

      _missing ->
        Map.put(params, "connection_id", ConnectionDefaults.ensure_api_connection_id!(tenant))
    end
  end

  defp put_connection_identity(params, :update, _surface, _tenant), do: params

  defp put_accepted_payment_date(params, %MutationContext{accepted_at: accepted_at}) do
    if Map.get(params, "payment_date") in [nil, ""] do
      Map.put(params, "payment_date", DateTime.to_date(accepted_at))
    else
      params
    end
  end

  defp bill_payment_locator(%BillPayment{} = bill_payment) do
    %{
      "connection_id" => bill_payment.connection_id,
      "source_id" => bill_payment.source_id,
      "source_system" => bill_payment.source_system
    }
  end

  defp bill_payment_locator(payload) when is_map(payload) do
    payload
    |> BillPaymentCodec.normalize_payload()
    |> BillPaymentCodec.target_locator!()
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
         expected.content_hash == BillPaymentCodec.content_hash(base) do
      :ok
    else
      {:error, :stale_expected_base}
    end
  end

  defp validate_event_base(nil, _event), do: :ok

  defp validate_event_base(expected, event),
    do: MutationEventContext.validate_base(expected, event)

  defp stringify_map(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_map(_invalid), do: %{}

  defp entity_connection(query, nil), do: where(query, [entity], is_nil(entity.connection_id))

  defp entity_connection(query, connection_id),
    do: where(query, [entity], entity.connection_id == ^connection_id)
end
