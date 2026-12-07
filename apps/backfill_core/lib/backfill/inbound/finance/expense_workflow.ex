# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseWorkflow do
  @moduledoc """
  Canonical expense ingestion workflow.
  """
  alias Backfill.Domains.Finance
  alias Backfill.Inbound.Finance.{ExpenseReactor, ReactorHelpers}
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Provenance.{Digest, ExpensePropagation}

  @document_type "finance.expense"

  def process(tenant, params, opts \\ []) do
    case Keyword.pop(opts, :actor_provenance) do
      {nil, opts} ->
        ReactorHelpers.process_with_reactor(
          ExpenseReactor,
          tenant,
          params,
          "inbound.expense",
          opts
        )

      {actor_provenance, opts} ->
        process_actor_command(tenant, params, actor_provenance, opts)
    end
  end

  def update(expense, attrs, opts \\ []) do
    ReactorHelpers.update_document(expense, attrs, @document_type, opts)
  end

  def submit(expense, opts \\ []) do
    ReactorHelpers.mutate_and_version(expense, %{}, :submit, @document_type, opts)
  end

  def approve(expense, opts \\ []) do
    attrs = %{approved_by: ReactorHelpers.approval_actor_label(opts)}
    ReactorHelpers.mutate_document(expense, attrs, :approve, opts)
  end

  def reject(expense, opts \\ []) do
    ReactorHelpers.mutate_and_version(expense, %{}, :reject, @document_type, opts)
  end

  def void(expense, opts \\ []) do
    ReactorHelpers.mutate_document(expense, %{}, :void, opts)
  end

  def delete(expense, opts \\ []) do
    ReactorHelpers.delete_or_void_document(expense, @document_type, opts)
  end

  @doc "Runs one authenticated semantic Expense action through the atomic writer."
  def perform_action(tenant, expense, action, attrs \\ %{}, opts \\ [])

  def perform_action(tenant, expense, action, attrs, opts)
      when action in [:submit, :approve, :reject, :void, :delete, :categorize] and is_map(attrs) do
    with {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, context} <- action_context(opts, provenance, action, command_key),
         {:ok, result} <-
           run_semantic_action(
             tenant,
             expense,
             action,
             attrs,
             context,
             command_key,
             Keyword.get(provenance, :event_idempotency_key, command_key),
             opts
           ),
         {:ok, updated} <-
           Finance.get_expense(result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, updated}
    else
      :error -> {:error, :expense_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  def perform_action(_tenant, _expense, _action, _attrs, _opts),
    do: {:error, :expense_action_invalid}

  @doc "Deterministically submits then approves one Expense in a single authenticated group."
  def post(tenant, expense, opts \\ []) do
    with {:ok, provenance} <- Keyword.fetch(opts, :actor_provenance),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, context} <- action_context(opts, provenance, :post, command_key),
         {:ok, submitted_result} <-
           run_semantic_action(
             tenant,
             expense,
             :submit,
             %{},
             context,
             command_key,
             command_key <> ":submit",
             Keyword.put(opts, :finalize_mutation_group?, false)
           ),
         {:ok, submitted} <-
           Finance.get_expense(submitted_result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ),
         {:ok, approved_result} <-
           run_semantic_action(
             tenant,
             submitted,
             :approve,
             %{},
             context,
             command_key,
             command_key <> ":approve",
             Keyword.put(opts, :finalize_mutation_group?, true)
           ),
         {:ok, approved} <-
           Finance.get_expense(approved_result.document_id,
             tenant: tenant.id,
             actor: Keyword.get(opts, :actor)
           ) do
      {:ok, approved}
    else
      :error -> {:error, :expense_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp action_context(opts, provenance, expected_action, command_key) do
    with {:ok, surface} <- Keyword.fetch(provenance, :surface),
         ^expected_action <- Keyword.get(provenance, :action) do
      ExpensePropagation.actor_context(
        Keyword.get(opts, :actor),
        surface,
        expected_action,
        command_key,
        provenance
      )
    else
      :error -> {:error, :expense_actor_provenance_required}
      _mismatch -> {:error, :expense_action_identity_mismatch}
    end
  end

  defp run_semantic_action(
         tenant,
         expense,
         action,
         attrs,
         context,
         _command_key,
         event_key,
         opts
       ) do
    with true <- expense.tenant_id == tenant.id,
         {:ok, payload} <-
           ExpensePropagation.action_payload(context, expense.id, action, attrs, event_key),
         {:ok, event} <-
           ExpensePropagation.event_context(context, payload, event_key,
             target_document_id: expense.id
           ),
         {:ok, result} <-
           ReactorHelpers.process_with_reactor(
             ExpenseReactor,
             tenant,
             payload,
             "inbound.expense",
             opts
             |> Keyword.put(:default_connection?, false)
             |> Keyword.put(:mutation_context, context)
             |> Keyword.put(:mutation_event, event)
             |> Keyword.put(:semantic_action, action)
           ) do
      {:ok, result}
    else
      false -> {:error, :tenant_mismatch}
      {:error, _reason} = error -> error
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
           ExpensePropagation.actor_context(
             Keyword.get(opts, :actor),
             surface,
             action,
             command_key,
             actor_provenance
           ) do
      params =
        params
        |> put_source_identity(action, surface, command_key)
        |> put_connection_identity(action, tenant)

      with {:ok, mutation_event} <-
             ExpensePropagation.event_context(mutation_context, params, command_key,
               target_document_id: target_document_id
             ) do
        opts =
          opts
          |> Keyword.put(:default_connection?, false)
          |> Keyword.put(:mutation_context, mutation_context)
          |> Keyword.put(:mutation_event, mutation_event)

        ReactorHelpers.process_with_reactor(
          ExpenseReactor,
          tenant,
          params,
          "inbound.expense",
          opts
        )
      end
    else
      true -> {:error, :expense_provenance_context_conflict}
      :error -> {:error, :expense_actor_provenance_required}
      {:error, _reason} = error -> error
    end
  end

  defp process_actor_command(_tenant, _params, _actor_provenance, _opts),
    do: {:error, :expense_actor_provenance_required}

  defp update_target(:create, actor_provenance) do
    if Keyword.has_key?(actor_provenance, :target_document_id) do
      {:error, :expense_create_target_not_allowed}
    else
      {:ok, nil}
    end
  end

  defp update_target(:update, actor_provenance) do
    case Keyword.fetch(actor_provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, target_document_id}

      _missing_or_invalid ->
        {:error, :expense_update_target_required}
    end
  end

  defp update_target(_action, _actor_provenance),
    do: {:error, :expense_actor_provenance_required}

  defp put_connection_identity(params, :create, tenant),
    do: ConnectionDefaults.put_api_connection_id(params, tenant)

  defp put_connection_identity(params, :update, _tenant), do: params

  defp put_source_identity(params, action, surface, command_key) do
    source_id =
      Map.get(params, "source_id") || Map.get(params, :source_id) ||
        Map.get(params, "expense_id") || Map.get(params, :expense_id)

    source_id =
      case {source_id, action} do
        {source_id, _action} when is_binary(source_id) and source_id != "" ->
          source_id

        {_missing, :create} ->
          {_scope, source_digest} =
            Digest.idempotency("expense-generated-source:#{surface}", command_key)

          "#{surface}-#{source_digest}"

        {_missing, _action} ->
          nil
      end

    if source_id do
      params
      |> Map.put("expense_id", source_id)
      |> Map.put("source_id", source_id)
    else
      params
    end
  end
end
