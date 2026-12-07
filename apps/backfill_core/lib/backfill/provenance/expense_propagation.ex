# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ExpensePropagation do
  @moduledoc """
  Shared trusted provenance builder for hosts that use the atomic Expense writer.

  Actor hosts own their authenticated request identity. This module builds the
  server-authored group context, resolves the exact Expense head, preserves the
  originally accepted base on retry, and assigns the next contiguous group
  ordinal without consulting canonical payload metadata for provenance authority.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Provenance.{Digest, MutationContext, MutationEventContext, ResourcePropagation}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Expense
  alias Backfill.TenantContext

  @doc "Builds one trusted group context for an authenticated Expense command."
  @spec actor_context(Actor.t(), :ui | :api | :mcp, atom(), String.t(), keyword()) ::
          {:ok, MutationContext.t()} | {:error, term()}
  def actor_context(actor, surface, action, command_key, opts \\ [])

  def actor_context(actor, surface, action, command_key, opts) do
    :expense
    |> ResourcePropagation.actor_context(actor, surface, action, command_key, opts)
    |> translate_result()
  end

  @doc "Builds one Expense event context and preserves its original base on retry."
  @spec event_context(MutationContext.t(), map(), String.t(), keyword()) ::
          {:ok, MutationEventContext.t()} | {:error, term()}
  def event_context(context, payload, event_key, opts \\ [])

  def event_context(%MutationContext{} = context, payload, event_key, opts)
      when is_map(payload) and is_binary(event_key) and is_list(opts) do
    :expense
    |> ResourcePropagation.event_context(context, payload, event_key, opts)
    |> translate_result()
  end

  def event_context(%MutationContext{}, _payload, _event_key, _opts),
    do: {:error, :expense_event_idempotency_key_required}

  @doc "Builds a server-owned payload for one semantic action from the exact current head."
  @spec action_payload(Ecto.UUID.t(), Ecto.UUID.t(), atom(), map()) ::
          {:ok, map()} | {:error, term()}
  def action_payload(tenant_id, expense_id, action, attrs \\ %{})

  def action_payload(tenant_id, expense_id, action, attrs)
      when is_binary(tenant_id) and is_binary(expense_id) and
             action in [:submit, :approve, :reject, :void, :delete, :categorize] and is_map(attrs) do
    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fn ->
        do_action_payload(tenant_id, expense_id, action, attrs)
      end)
    end)
  end

  def action_payload(_tenant_id, _expense_id, _action, _attrs),
    do: {:error, :expense_action_invalid}

  @doc "Returns the originally accepted semantic input on retry, otherwise builds it from the head."
  @spec action_payload(MutationContext.t(), Ecto.UUID.t(), atom(), map(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def action_payload(%MutationContext{} = context, expense_id, action, attrs, event_key)
      when is_binary(expense_id) and is_binary(event_key) do
    TenantContext.with(context.tenant_id, fn ->
      Repo.with_tenant(context.tenant_id, fn ->
        do_retry_action_payload(context, expense_id, action, attrs, event_key)
      end)
    end)
  end

  defp do_action_payload(tenant_id, expense_id, action, attrs) do
    expense =
      Expense
      |> where([expense], expense.tenant_id == ^tenant_id and expense.id == ^expense_id)
      |> Repo.one()

    with %Expense{} = expense <- expense,
         {:ok, version} <- current_expense_version(tenant_id, expense.id),
         :ok <- validate_action_state(expense.approval_status, action),
         {:ok, payload} <- apply_action(version.payload, action, attrs) do
      {:ok, put_expense_id(payload)}
    else
      nil -> {:error, :expense_action_target_missing}
      {:error, _reason} = error -> error
    end
  end

  defp do_retry_action_payload(context, expense_id, action, attrs, event_key) do
    group_attrs = MutationContext.to_group_attributes(context)
    event_scope = "#{context.idempotency_scope}:expense"
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key)
    group = find_group(context.tenant_id, group_attrs)
    mutation = group && find_mutation(context.tenant_id, group.id, event_scope, event_key_hash)

    case mutation do
      %CanonicalMutation{document_id: ^expense_id, command: %{"input_payload" => payload}} ->
        {:ok, put_expense_id(payload)}

      %CanonicalMutation{} ->
        {:error, :expense_update_target_mismatch}

      nil ->
        action_payload(context.tenant_id, expense_id, action, attrs)
    end
  end

  defp find_group(tenant_id, attrs) do
    LedgerMutationGroup
    |> where(
      [group],
      group.tenant_id == ^tenant_id and group.idempotency_scope == ^attrs.idempotency_scope and
        group.idempotency_key_hash == ^attrs.idempotency_key_hash
    )
    |> Repo.one()
  end

  defp find_mutation(tenant_id, group_id, scope, key_hash) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group_id and
        mutation.event_idempotency_scope == ^scope and
        mutation.event_idempotency_key_hash == ^key_hash
    )
    |> Repo.one()
  end

  defp current_expense_version(tenant_id, expense_id) do
    CanonicalVersion
    |> where(
      [version],
      version.tenant_id == ^tenant_id and version.document_id == ^expense_id and
        version.latest == true
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :expense_head_missing}
      version -> {:ok, version}
    end
  end

  defp validate_action_state(:draft, :submit), do: :ok

  defp validate_action_state(:pending_approval, action) when action in [:approve, :reject],
    do: :ok

  defp validate_action_state(status, :void)
       when status in [:draft, :pending_approval, :approved, :rejected],
       do: :ok

  defp validate_action_state(status, :delete)
       when status in [:draft, :pending_approval, :approved, :rejected],
       do: :ok

  defp validate_action_state(_status, :categorize), do: :ok
  defp validate_action_state(_status, _action), do: {:error, :expense_action_state_invalid}

  defp apply_action(payload, :submit, _attrs),
    do: {:ok, Map.put(payload, "approval_status", "pending_approval")}

  defp apply_action(payload, :approve, _attrs),
    do: {:ok, Map.put(payload, "approval_status", "approved")}

  defp apply_action(payload, :reject, _attrs),
    do: {:ok, Map.put(payload, "approval_status", "rejected")}

  defp apply_action(payload, :void, _attrs),
    do: {:ok, Map.put(payload, "approval_status", "void")}

  defp apply_action(payload, :delete, _attrs),
    do: {:ok, Map.put(payload, "approval_status", "void")}

  defp apply_action(payload, :categorize, attrs) do
    allowed = [:category, :expense_account_id, :expense_account_code, :payment_account_id]

    if Enum.all?(Map.keys(attrs), &(&1 in allowed)) and
         Enum.any?([:expense_account_id, :payment_account_id], &Map.has_key?(attrs, &1)) do
      {:ok,
       Enum.reduce(attrs, payload, fn {field, value}, updated ->
         Map.put(updated, Atom.to_string(field), value)
       end)}
    else
      {:error, :expense_categorization_invalid}
    end
  end

  defp put_expense_id(payload) do
    Map.put(
      payload,
      "expense_id",
      Map.get(payload, "expense_id") || Map.get(payload, "source_id")
    )
  end

  defp translate_result(
         {:error, {:resource_actor_command_not_supported, _reference, surface, action}}
       ),
       do: {:error, {:expense_actor_command_not_supported, surface, action}}

  defp translate_result({:error, :resource_command_idempotency_key_required}),
    do: {:error, :expense_command_idempotency_key_required}

  defp translate_result({:error, :resource_event_idempotency_key_required}),
    do: {:error, :expense_event_idempotency_key_required}

  defp translate_result({:error, {:invalid_resource_provenance, _reference, message}}),
    do: {:error, {:invalid_expense_provenance, message}}

  defp translate_result({:error, :resource_update_target_required}),
    do: {:error, :expense_update_target_required}

  defp translate_result({:error, :resource_update_target_missing}),
    do: {:error, :expense_update_target_missing}

  defp translate_result({:error, :resource_update_locator_missing}),
    do: {:error, :expense_update_locator_missing}

  defp translate_result({:error, :resource_update_target_mismatch}),
    do: {:error, :expense_update_target_mismatch}

  defp translate_result({:error, :resource_head_missing}),
    do: {:error, :expense_head_missing}

  defp translate_result(result), do: result
end
