# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BillPaymentApplication do
  @moduledoc """
  Atomic settlement projection for authenticated BillPayment commands.

  The BillPayment mutation is always the root. This companion locks the exact BillPayment
  target before the root effect, then derives application evidence from the
  authenticated post-hook root payload and locks the exact VendorBill heads and
  settlement edges before final acceptance. It reconciles additions, changes, and
  withdrawals and appends deterministic VendorBill balance children with authenticated
  parent/root mutation links in the same database transaction.

  `DocumentEdge` remains the current graph projection. Its metadata points back to
  the BillPayment root and reciprocal VendorBill child occurrences, while immutable
  BillPayment/VendorBill versions and mutations retain the complete A-B-A history.
  """

  import Ecto.Query

  alias Backfill.Domains.Document

  alias Backfill.Provenance.{
    BillPaymentVendorBillChild,
    Digest,
    DocumentTypeTransition,
    MutationContext,
    ResourceAtomicCompanion,
    ResourcePropagation,
    ResourceWriter,
    SettlementValidation,
    StoredIntegrity
  }

  alias Backfill.Provenance.Adapters.BillPayment, as: BillPaymentAdapter
  alias Backfill.Provenance.Codecs.BillPayment, as: BillPaymentCodec
  alias Backfill.Provenance.Specs.BillPayment, as: BillPaymentSpec
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Repo
  alias Backfill.Resources.DocumentEdge
  alias Backfill.Resources.Finance.{BillPayment, VendorBill}

  @behaviour ResourceAtomicCompanion

  @schema_version 1
  @active_status "active"
  @withdrawn_status "withdrawn"
  @vendor_bill_document_types ["finance.vendor_bill", "vendor_bill"]

  @enforce_keys [
    :tenant_id,
    :group_kind,
    :action,
    :root_action,
    :source_evidence
  ]
  defstruct @enforce_keys ++ [:fault_stage]

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          group_kind: atom(),
          action: atom(),
          root_action: :create | :update,
          source_evidence: map(),
          fault_stage: term()
        }

  @doc "Builds the server-owned application companion for one accepted BillPayment root."
  @spec new(MutationContext.t(), atom(), :create | :update, map(), keyword()) :: t()
  def new(
        %MutationContext{} = context,
        action,
        root_action,
        payload,
        opts \\ []
      )
      when is_atom(action) and root_action in [:create, :update] and is_map(payload) do
    %__MODULE__{
      tenant_id: context.tenant_id,
      group_kind: context.group_kind,
      action: action,
      root_action: root_action,
      source_evidence: evidence(context, action, root_action, payload),
      fault_stage: Keyword.get(opts, :bill_payment_application_fault)
    }
  end

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{group_kind: group_kind}), do: group_kind

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = companion,
        %MutationContext{} = context,
        %{
          input_payload: payload,
          opts: opts,
          spec: BillPaymentSpec,
          target_locator: locator
        }
      ) do
    with :ok <- validate_context(companion, context, payload, opts),
         :ok <- lock_bill_payment_target(context.tenant_id, locator),
         {:ok, bill_payment} <- bill_payment_target(companion, context.tenant_id, locator),
         :ok <- lock_bill_payment_head(context.tenant_id, bill_payment) do
      {:ok,
       %{
         actor: Keyword.get(opts, :actor),
         context: context,
         bill_payment: bill_payment
       }}
    end
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :bill_payment_application_companion_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %{context: context, bill_payment: prepared_payment, actor: actor},
        %{mutation: root_mutation} = effect
      ) do
    with :ok <- maybe_inject_fault(companion, :after_bill_payment),
         {:ok, payload, application_evidence} <-
           effective_application(companion, root_mutation),
         {:ok, bill_payment} <-
           effective_payment(effect, prepared_payment, context.tenant_id, root_mutation),
         {:ok, desired} <- desired_allocations(payload, companion.action),
         {:ok, bill_payment_amount} <- bill_payment_amount(payload),
         :ok <- validate_bill_payment_capacity(desired, bill_payment_amount),
         edge_snapshot <- bill_payment_edges(context.tenant_id, bill_payment),
         impacted_ids <- impacted_vendor_bill_ids(edge_snapshot, desired),
         {:ok, vendor_bills} <- lock_vendor_bills(context.tenant_id, impacted_ids),
         existing <- lock_bill_payment_edges(context.tenant_id, bill_payment),
         :ok <- validate_locked_bill_payment_edges(existing, desired, impacted_ids),
         :ok <-
           validate_vendor_bill_vendors(
             payload,
             desired,
             vendor_bills,
             root_mutation.command
           ),
         :ok <-
           SettlementValidation.allocation_units(
             :bill_payment,
             context.tenant_id,
             payload,
             desired,
             vendor_bills
           ),
         {:ok, heads} <- exact_vendor_bill_heads(context.tenant_id, vendor_bills),
         incoming <- lock_incoming_edges(context.tenant_id, impacted_ids),
         :ok <- validate_active_edge_amounts(incoming),
         {:ok, plans} <-
           build_plans(bill_payment, existing, desired, vendor_bills, heads, incoming),
         {:ok, notifications, children} <-
           reconcile_plans(
             plans,
             companion,
             application_evidence,
             context,
             actor,
             root_mutation
           ) do
      {:ok,
       effect
       |> Map.update(:notifications, notifications, &(&1 ++ notifications))
       |> Map.put(:application_children, Enum.reverse(children))}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :bill_payment_application_companion_invalid}

  defp reconcile_plans(plans, companion, evidence, context, actor, root_mutation) do
    Enum.reduce_while(plans, {:ok, [], []}, fn plan, {:ok, notifications, children} ->
      case reconcile_vendor_bill(companion, evidence, context, actor, root_mutation, plan) do
        {:ok, edge_notifications, child} ->
          {:cont, {:ok, notifications ++ edge_notifications, [child | children]}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp effective_application(companion, root_mutation) do
    with %{"payload" => payload, "application_evidence" => stored_evidence}
         when is_map(payload) and is_map(stored_evidence) <- root_mutation.command,
         {:ok, expected_evidence} <-
           BillPaymentCodec.application_evidence(companion.source_evidence, payload),
         true <- stored_evidence == expected_evidence do
      {:ok, payload, stored_evidence}
    else
      false -> {:error, :bill_payment_application_evidence_mismatch}
      {:error, _reason} = error -> error
      _invalid -> {:error, :bill_payment_application_evidence_missing}
    end
  end

  defp effective_payment(
         %{document: %BillPayment{} = bill_payment},
         prepared_payment,
         tenant_id,
         root_mutation
       ) do
    with true <- bill_payment.tenant_id == tenant_id,
         true <- bill_payment.id == root_mutation.document_id,
         true <- is_nil(prepared_payment) or prepared_payment.id == bill_payment.id do
      {:ok, bill_payment}
    else
      false -> {:error, :bill_payment_application_target_mismatch}
    end
  end

  defp effective_payment(_effect, _prepared_payment, _tenant_id, _root_mutation),
    do: {:error, :bill_payment_application_target_missing}

  defp validate_context(companion, context, payload, opts) do
    command_action = Keyword.get(opts, :command_action)
    semantic_action = Keyword.get(opts, :semantic_action)

    expected_semantic_action =
      if companion.action in [:void, :delete], do: companion.action, else: nil

    expected_evidence =
      evidence(context, companion.action, companion.root_action, payload)

    cond do
      companion.tenant_id != context.tenant_id ->
        {:error, :tenant_mismatch}

      companion.group_kind != context.group_kind ->
        {:error, :bill_payment_application_group_kind_mismatch}

      companion.source_evidence != expected_evidence ->
        {:error, :bill_payment_application_evidence_mismatch}

      command_action != companion.root_action ->
        {:error, :bill_payment_application_root_action_mismatch}

      semantic_action != expected_semantic_action ->
        {:error, :bill_payment_application_semantic_action_mismatch}

      true ->
        :ok
    end
  end

  defp evidence(context, action, root_action, payload) do
    normalized = BillPaymentCodec.normalize_payload(payload)

    state = %{
      "action" => Atom.to_string(action),
      "root_action" => Atom.to_string(root_action),
      "target_locator" => BillPaymentCodec.target_locator!(normalized),
      "tenant_id" => context.tenant_id
    }

    %{
      "digest" => Digest.component("bill-payment-application-authority", state),
      "kind" => "bill_payment_application_authority",
      "schema_version" => @schema_version,
      "state" => state
    }
  end

  defp lock_bill_payment_target(tenant_id, locator) do
    ResourceWriter.target_lock_namespace(BillPaymentSpec, tenant_id)
    |> Repo.advisory_xact_lock(Digest.component("target-locator", locator, 8_192))
  end

  defp bill_payment_target(%{root_action: :create}, tenant_id, locator) do
    case BillPaymentAdapter.locate_document(tenant_id, locator) do
      nil -> {:ok, nil}
      _existing -> {:error, :bill_payment_application_create_target_exists}
    end
  end

  defp bill_payment_target(%{root_action: :update}, tenant_id, locator) do
    case BillPaymentAdapter.locate_document(tenant_id, locator) do
      nil -> {:error, :bill_payment_application_target_missing}
      bill_payment -> {:ok, bill_payment}
    end
  end

  defp lock_bill_payment_head(_tenant_id, nil), do: :ok

  defp lock_bill_payment_head(tenant_id, bill_payment),
    do: Repo.document_version_xact_lock(tenant_id, bill_payment.id)

  defp desired_allocations(_payload, action) when action in [:void, :delete], do: {:ok, %{}}

  defp desired_allocations(%{"status" => status}, _action) when status != "completed",
    do: {:ok, %{}}

  defp desired_allocations(payload, _action) do
    payload
    |> Map.get("allocations", [])
    |> Enum.reduce_while({:ok, %{}}, &put_desired_allocation/2)
  end

  defp put_desired_allocation(allocation, {:ok, desired}) do
    allocation_id = Map.get(allocation, "allocation_id")

    with {:ok, vendor_bill_id} <-
           cast_uuid(Map.get(allocation, "bill_id"), :bill_payment_vendor_bill_id_invalid),
         :ok <- require_allocation_id(allocation_id),
         :ok <- require_new_vendor_bill_allocation(desired, vendor_bill_id),
         {:ok, amount} <- positive_decimal(Map.get(allocation, "amount")) do
      exact = %{
        allocation: allocation,
        allocation_id: allocation_id,
        amount: amount,
        vendor_bill_id: vendor_bill_id
      }

      {:cont, {:ok, Map.put(desired, vendor_bill_id, exact)}}
    else
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp require_allocation_id(id) when is_binary(id) and id != "", do: :ok
  defp require_allocation_id(_id), do: {:error, :bill_payment_allocation_id_required}

  defp require_new_vendor_bill_allocation(desired, vendor_bill_id) do
    if Map.has_key?(desired, vendor_bill_id),
      do: {:error, :bill_payment_allocation_vendor_bill_duplicate},
      else: :ok
  end

  defp bill_payment_amount(payload) do
    case Decimal.cast(Map.get(payload, "amount")) do
      {:ok, amount} ->
        if Decimal.compare(amount, 0) == :gt,
          do: {:ok, amount},
          else: {:error, :bill_payment_amount_invalid}

      :error ->
        {:error, :bill_payment_amount_invalid}
    end
  end

  defp validate_bill_payment_capacity(desired, bill_payment_amount) do
    allocated =
      desired
      |> Map.values()
      |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.amount, &2))

    if Decimal.compare(allocated, bill_payment_amount) in [:lt, :eq],
      do: :ok,
      else: {:error, :bill_payment_allocation_exceeds_payment}
  end

  defp bill_payment_edges(_tenant_id, nil), do: []

  defp bill_payment_edges(tenant_id, bill_payment) do
    tenant_id
    |> bill_payment_edges_query(bill_payment)
    |> Repo.all()
  end

  defp lock_bill_payment_edges(_tenant_id, nil), do: []

  defp lock_bill_payment_edges(tenant_id, bill_payment) do
    tenant_id
    |> bill_payment_edges_query(bill_payment)
    |> lock("FOR UPDATE")
    |> Repo.all()
  end

  defp bill_payment_edges_query(tenant_id, bill_payment) do
    DocumentEdge
    |> where(
      [edge],
      edge.tenant_id == ^tenant_id and edge.source_document_id == ^bill_payment.id and
        edge.edge_type == :settles and edge.target_document_type == "vendor_bill"
    )
    |> order_by([edge], asc: edge.target_document_id)
  end

  defp impacted_vendor_bill_ids(existing, desired) do
    existing_ids =
      existing
      |> Enum.filter(&active_edge?/1)
      |> Enum.map(& &1.target_document_id)

    (existing_ids ++ Map.keys(desired))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp validate_locked_bill_payment_edges(existing, desired, impacted_ids) do
    if impacted_vendor_bill_ids(existing, desired) == impacted_ids,
      do: :ok,
      else: {:error, :bill_payment_application_edge_set_changed}
  end

  defp lock_vendor_bills(_tenant_id, []), do: {:ok, %{}}

  defp lock_vendor_bills(tenant_id, vendor_bill_ids) do
    vendor_bills =
      VendorBill
      |> where(
        [vendor_bill],
        vendor_bill.tenant_id == ^tenant_id and vendor_bill.id in ^vendor_bill_ids
      )
      |> order_by([vendor_bill], asc: vendor_bill.id)
      |> lock("FOR UPDATE")
      |> Repo.all()

    if Enum.map(vendor_bills, & &1.id) == vendor_bill_ids do
      Enum.each(vendor_bill_ids, &Repo.document_version_xact_lock(tenant_id, &1))
      {:ok, Map.new(vendor_bills, &{&1.id, &1})}
    else
      {:error, :bill_payment_vendor_bill_dependency_missing}
    end
  end

  defp validate_vendor_bill_vendors(_payload, desired, _vendor_bills, _command)
       when map_size(desired) == 0,
       do: :ok

  defp validate_vendor_bill_vendors(payload, desired, vendor_bills, command) do
    authenticated_vendor = get_in(command, ["entity_reads", "vendor"])

    with {:ok, vendor_id} <-
           cast_uuid(Map.get(payload, "vendor_id"), :bill_payment_vendor_id_required),
         %{"id" => ^vendor_id} <- authenticated_vendor,
         true <-
           desired
           |> Map.keys()
           |> Enum.all?(fn vendor_bill_id ->
             to_string(Map.fetch!(vendor_bills, vendor_bill_id).vendor_id) in [
               vendor_id,
               authenticated_vendor["source_id"]
             ]
           end) do
      :ok
    else
      false -> {:error, :bill_payment_vendor_bill_vendor_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp exact_vendor_bill_heads(_tenant_id, vendor_bills) when map_size(vendor_bills) == 0,
    do: {:ok, %{}}

  defp exact_vendor_bill_heads(tenant_id, vendor_bills) do
    vendor_bills
    |> Map.keys()
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn vendor_bill_id, {:ok, heads} ->
      case StoredIntegrity.current_head(tenant_id, vendor_bill_id, @vendor_bill_document_types) do
        {:ok, %{version: head}} ->
          {:cont, {:ok, Map.put(heads, vendor_bill_id, head)}}

        {:error, :stored_history_missing} ->
          {:halt, {:error, :bill_payment_vendor_bill_head_missing}}

        {:error, _reason} ->
          {:halt, {:error, :bill_payment_vendor_bill_head_integrity_invalid}}
      end
    end)
  end

  defp lock_incoming_edges(_tenant_id, []), do: []

  defp lock_incoming_edges(tenant_id, vendor_bill_ids) do
    DocumentEdge
    |> where(
      [edge],
      edge.tenant_id == ^tenant_id and edge.target_document_id in ^vendor_bill_ids and
        edge.edge_type == :settles and edge.target_document_type == "vendor_bill"
    )
    |> order_by([edge], asc: edge.target_document_id, asc: edge.source_document_id)
    |> lock("FOR UPDATE")
    |> Repo.all()
  end

  defp validate_active_edge_amounts(edges) do
    edges
    |> Enum.filter(&active_edge?/1)
    |> Enum.reduce_while(:ok, fn edge, :ok ->
      case edge_amount(get_in(edge.metadata || %{}, ["amount"])) do
        {:ok, _amount} -> {:cont, :ok}
        {:error, _reason} -> {:halt, {:error, :bill_payment_settlement_edge_amount_invalid}}
      end
    end)
  end

  defp build_plans(bill_payment, existing, desired, vendor_bills, heads, incoming) do
    bill_payment_id = bill_payment && bill_payment.id
    existing_by_vendor_bill = Map.new(existing, &{&1.target_document_id, &1})

    impacted_ids =
      existing
      |> impacted_vendor_bill_ids(desired)

    impacted_ids
    |> Enum.reduce_while(
      {:ok, []},
      &build_vendor_bill_plan(
        &1,
        &2,
        bill_payment_id,
        existing_by_vendor_bill,
        desired,
        vendor_bills,
        heads,
        incoming
      )
    )
    |> case do
      {:ok, plans} -> {:ok, Enum.sort_by(plans, & &1.vendor_bill.id)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp build_vendor_bill_plan(
         vendor_bill_id,
         {:ok, plans},
         bill_payment_id,
         existing_by_vendor_bill,
         desired,
         vendor_bills,
         heads,
         incoming
       ) do
    vendor_bill = Map.fetch!(vendor_bills, vendor_bill_id)
    edge = Map.get(existing_by_vendor_bill, vendor_bill_id)
    requested = Map.get(desired, vendor_bill_id)
    change = edge_change(edge, requested)

    active_edges =
      Enum.filter(incoming, fn candidate ->
        candidate.target_document_id == vendor_bill_id and active_edge?(candidate)
      end)

    other_edges = Enum.reject(active_edges, &(&1.source_document_id == bill_payment_id))

    with {:ok, recorded_paid} <- sum_edge_amounts(active_edges),
         :ok <-
           SettlementValidation.paid_projection(:bill_payment, vendor_bill, recorded_paid, change),
         {:ok, other_paid} <- sum_edge_amounts(other_edges),
         {:ok, plan} <-
           vendor_bill_plan(
             vendor_bill_id,
             vendor_bill,
             edge,
             requested,
             change,
             Map.fetch!(heads, vendor_bill_id),
             other_paid
           ) do
      next_plans = if change == :none, do: plans, else: [plan | plans]
      {:cont, {:ok, next_plans}}
    else
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp vendor_bill_plan(vendor_bill_id, vendor_bill, edge, requested, change, head, other_paid) do
    requested_amount = if requested, do: requested.amount, else: Decimal.new(0)
    remaining = Decimal.sub(vendor_bill.total_amount, other_paid)

    if Decimal.compare(requested_amount, remaining) in [:lt, :eq] do
      {:ok,
       %{
         change: change,
         edge: edge,
         head: head,
         vendor_bill: vendor_bill,
         requested: requested,
         total_paid: Decimal.add(other_paid, requested_amount)
       }}
    else
      {:error, {:bill_payment_allocation_exceeds_vendor_bill_balance, vendor_bill_id}}
    end
  end

  defp edge_change(nil, nil), do: :none
  defp edge_change(nil, _requested), do: :activate

  defp edge_change(edge, nil) do
    if active_edge?(edge), do: :withdraw, else: :none
  end

  defp edge_change(edge, requested) do
    amount = get_in(edge.metadata || %{}, ["amount"])
    allocation_id = get_in(edge.metadata || %{}, ["allocation_id"])

    with true <- active_edge?(edge),
         {:ok, persisted_amount} <- edge_amount(amount),
         true <- Decimal.compare(persisted_amount, requested.amount) == :eq,
         true <- allocation_id == requested.allocation_id do
      :none
    else
      _changed -> :update
    end
  end

  defp sum_edge_amounts(edges) do
    Enum.reduce_while(edges, {:ok, Decimal.new(0)}, fn edge, {:ok, total} ->
      case edge_amount(get_in(edge.metadata || %{}, ["amount"])) do
        {:ok, amount} -> {:cont, {:ok, Decimal.add(total, amount)}}
        {:error, _reason} -> {:halt, {:error, :bill_payment_settlement_edge_amount_invalid}}
      end
    end)
  end

  defp reconcile_vendor_bill(
         companion,
         application_evidence,
         context,
         actor,
         root_mutation,
         plan
       ) do
    with {:ok, edge, first_notifications} <-
           project_edge(
             application_evidence,
             context,
             actor,
             root_mutation,
             plan
           ),
         :ok <- maybe_inject_fault(companion, {:after_edge, plan.vendor_bill.id}),
         {:ok, head} <-
           ensure_vendor_bill_document_type(
             context,
             actor,
             root_mutation,
             plan.vendor_bill,
             plan.head
           ),
         {:ok, child} <-
           persist_vendor_bill_child(
             context,
             actor,
             root_mutation,
             plan,
             head
           ),
         :ok <- maybe_inject_fault(companion, {:after_vendor_bill, plan.vendor_bill.id}),
         {:ok, final_notifications} <-
           authenticate_edge_child(
             context,
             actor,
             edge,
             child
           ) do
      {:ok, first_notifications ++ final_notifications, child}
    end
  end

  defp project_edge(
         application_evidence,
         context,
         actor,
         root_mutation,
         %{change: :withdraw} = plan
       ) do
    metadata =
      (plan.edge.metadata || %{})
      |> Map.put("application_status", @withdrawn_status)
      |> Map.put("application_evidence_digest", application_evidence["digest"])
      |> Map.put("bill_payment_mutation_id", root_mutation.id)
      |> Map.put("withdrawn_amount", get_in(plan.edge.metadata || %{}, ["amount"]))
      |> Map.put("withdrawal_mutation_id", root_mutation.id)
      |> Map.delete("vendor_bill_mutation_id")
      |> Map.delete("vendor_bill_version_id")

    update_edge(plan.edge, metadata, context.tenant_id, actor)
  end

  defp project_edge(application_evidence, context, actor, root_mutation, plan) do
    requested = plan.requested

    metadata =
      ((plan.edge && plan.edge.metadata) || %{})
      |> Map.put("allocation_id", requested.allocation_id)
      |> Map.put("allocated_on", Map.get(requested.allocation, "allocated_on"))
      |> Map.put("amount", decimal_string(requested.amount))
      |> Map.put("application_status", @active_status)
      |> Map.put("application_evidence_digest", application_evidence["digest"])
      |> Map.put("bill_payment_mutation_id", root_mutation.id)
      |> Map.delete("withdrawal_mutation_id")
      |> Map.delete("withdrawn_amount")
      |> Map.delete("vendor_bill_mutation_id")
      |> Map.delete("vendor_bill_version_id")

    attrs = %{
      tenant_id: context.tenant_id,
      source_document_id: root_mutation.document_id,
      source_document_type: "bill_payment",
      target_document_id: plan.vendor_bill.id,
      target_document_type: "vendor_bill",
      edge_type: :settles,
      source_system: "bill_payment_application",
      source_ref: requested.allocation_id,
      metadata: metadata
    }

    create_edge(attrs, context.tenant_id, actor)
  end

  defp ensure_vendor_bill_document_type(
         _context,
         _actor,
         _root_mutation,
         _vendor_bill,
         %{
           document_type: "finance.vendor_bill"
         } = head
       ),
       do: {:ok, head}

  defp ensure_vendor_bill_document_type(context, actor, root_mutation, vendor_bill, %{
         document_type: "vendor_bill"
       }) do
    DocumentTypeTransition.transition_vendor_bill_child(
      context,
      actor,
      root_mutation.id,
      vendor_bill.id
    )
  end

  defp ensure_vendor_bill_document_type(_context, _actor, _root_mutation, _vendor_bill, _head),
    do: {:error, :bill_payment_vendor_bill_head_document_type_invalid}

  defp persist_vendor_bill_child(context, actor, root_mutation, plan, head) do
    payload =
      head.payload
      |> Map.put("bill_id", plan.vendor_bill.source_id)
      |> Map.put("source_id", plan.vendor_bill.source_id)
      |> Map.put("source_system", plan.vendor_bill.source_system)
      |> Map.put("connection_id", plan.vendor_bill.connection_id)
      |> Map.put("amount_paid", decimal_string(plan.total_paid))

    event_key =
      "#{context.idempotency_key}:vendor_bill:#{plan.vendor_bill.id}:bill-payment-application"

    with child_companion <-
           BillPaymentVendorBillChild.new(
             context,
             payload,
             plan.vendor_bill.id,
             root_mutation.id
           ),
         {:ok, event} <-
           ResourcePropagation.event_context(
             :vendor_bill,
             context,
             payload,
             event_key,
             target_document_id: plan.vendor_bill.id,
             causation_mutation_id: root_mutation.id,
             root_mutation_id: root_mutation.id
           ),
         {:ok, result} <-
           ResourceAtomicCompanion.write_child(
             VendorBillSpec,
             %{id: context.tenant_id},
             payload,
             "inbound.vendor_bill",
             actor: actor,
             atomic_companion: child_companion,
             atomic_companion_evidence:
               BillPaymentVendorBillChild.source_evidence(child_companion),
             command_action: :update,
             default_connection?: false,
             finalize_mutation_group?: false,
             mutation_context: context,
             mutation_event: event,
             quarantine?: false,
             reactor_async?: false,
             semantic_action: :update_payment_balance,
             workflow_tracking?: false
           ) do
      {:ok,
       %{
         vendor_bill_id: plan.vendor_bill.id,
         mutation_id: result.mutation_id,
         outcome: result.mutation_outcome,
         version_id: result.document_version_id
       }}
    end
  end

  defp authenticate_edge_child(context, actor, edge, child) do
    metadata =
      (edge.metadata || %{})
      |> Map.put("vendor_bill_mutation_id", child.mutation_id)
      |> Map.put("vendor_bill_version_id", child.version_id)

    case update_edge(edge, metadata, context.tenant_id, actor) do
      {:ok, _edge, notifications} -> {:ok, notifications}
      {:error, _reason} = error -> error
    end
  end

  defp create_edge(attrs, tenant_id, actor) do
    opts =
      [tenant: tenant_id, return_notifications?: true]
      |> maybe_put(:actor, actor)

    case Document.create_document_edge(attrs, opts) do
      {:ok, edge, notifications} -> {:ok, edge, notifications}
      {:ok, edge} -> {:ok, edge, []}
      {:error, reason} -> {:error, {:bill_payment_application_edge_failed, reason}}
    end
  end

  defp update_edge(edge, metadata, tenant_id, actor) do
    opts =
      [tenant: tenant_id, return_notifications?: true]
      |> maybe_put(:actor, actor)

    case Document.update_document_edge_metadata(edge, %{metadata: metadata}, opts) do
      {:ok, updated, notifications} -> {:ok, updated, notifications}
      {:ok, updated} -> {:ok, updated, []}
      {:error, reason} -> {:error, {:bill_payment_application_edge_failed, reason}}
    end
  end

  defp active_edge?(%{metadata: metadata}) do
    metadata = metadata || %{}
    Map.get(metadata, "application_status") != @withdrawn_status
  end

  defp positive_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        if Decimal.compare(decimal, 0) == :gt,
          do: {:ok, decimal},
          else: {:error, :bill_payment_allocation_amount_invalid}

      :error ->
        {:error, :bill_payment_allocation_amount_invalid}
    end
  end

  defp edge_amount(value) when value in [nil, ""], do: {:ok, Decimal.new(0)}
  defp edge_amount(value), do: non_negative_decimal(value)

  defp non_negative_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        if Decimal.compare(decimal, 0) in [:gt, :eq],
          do: {:ok, decimal},
          else: {:error, :bill_payment_settlement_edge_amount_invalid}

      :error ->
        {:error, :bill_payment_settlement_edge_amount_invalid}
    end
  end

  defp cast_uuid(value, reason) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, reason}
    end
  end

  defp decimal_string(decimal),
    do: decimal |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp maybe_inject_fault(%{fault_stage: stage}, stage),
    do: {:error, {:bill_payment_application_fault, stage}}

  defp maybe_inject_fault(_companion, _stage), do: :ok

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
