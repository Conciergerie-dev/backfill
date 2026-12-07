# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransactions.Batch do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.BankTransaction
  alias BackfillWeb.Api.BankTransactions.Params

  def process(transactions, tenant_id, actor) do
    Enum.map(transactions, fn txn_params ->
      process_transaction(txn_params, tenant_id, actor)
    end)
  end

  defp process_transaction(%{"id" => id} = params, tenant_id, actor) do
    case BankTransaction
         |> filter(id == ^id)
         |> Ash.read_one(actor: actor, tenant: tenant_id) do
      {:ok, nil} ->
        {:error, {id, "not found"}}

      {:ok, transaction} ->
        action = params["action"] || "categorize"
        do_action(transaction, action, params, tenant_id, actor)

      {:error, _} ->
        {:error, {id, "fetch error"}}
    end
  end

  defp process_transaction(_params, _tenant_id, _actor) do
    {:error, {nil, "missing id"}}
  end

  defp do_action(transaction, "exclude", params, tenant_id, actor) do
    reason = params["exclude_reason"]

    case Ash.update(transaction, %{reason: reason},
           action: :exclude,
           actor: actor,
           tenant: tenant_id
         ) do
      {:ok, updated} -> {:ok, updated}
      {:error, _} -> {:error, {transaction.id, "exclude failed"}}
    end
  end

  defp do_action(transaction, "categorize", params, tenant_id, actor) do
    {:ok, attrs} = Params.categorization_attrs(params)

    case Ash.update(transaction, attrs, action: :categorize, actor: actor, tenant: tenant_id) do
      {:ok, updated} ->
        {:ok, updated}

      {:error, _} ->
        {:error, {transaction.id, "categorize failed"}}
    end
  end

  defp do_action(transaction, action, _params, _tenant_id, _actor) do
    {:error, {transaction.id, "unknown action: #{action}"}}
  end
end
