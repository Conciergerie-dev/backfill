# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.AccountIngest do
  @moduledoc """
  Shared account ingest helpers for API surfaces.
  """

  alias Backfill.Contracts.Surface.Account, as: AccountContract
  alias Backfill.Domains.Ledger

  def create(params, tenant_id, actor, source_system) when is_map(params) do
    with {:ok, attrs} <- attrs(params, tenant_id, source_system) do
      Ledger.create_canonical_account(attrs, tenant: tenant_id, actor: actor)
    end
  end

  def update(account, params, tenant_id, actor) when is_map(params) do
    attrs = update_attrs(params)

    Ledger.update_canonical_account(account, attrs, tenant: tenant_id, actor: actor)
  end

  def bulk_create(accounts, tenant_id, actor, source_system) when is_list(accounts) do
    accounts
    |> Enum.with_index()
    |> Enum.map(&create_indexed(&1, tenant_id, actor, source_system))
  end

  defp create_indexed({params, index}, tenant_id, actor, source_system) when is_map(params) do
    case create(params, tenant_id, actor, source_system) do
      {:ok, record} -> {:ok, index, record}
      {:error, {:invalid_payload, errors}} -> {:error, index, errors}
      {:error, error} -> {:error, index, %{base: inspect(error)}}
    end
  end

  defp create_indexed({_params, index}, _tenant_id, _actor, _source_system) do
    {:error, index, %{account: "must be an object"}}
  end

  defp attrs(params, tenant_id, source_system) do
    params =
      params
      |> put_default_account_id(source_system)
      |> Map.put("source_system", source_system)

    case AccountContract.validate(params) do
      {:ok, validated} ->
        {:ok,
         %{
           tenant_id: tenant_id,
           source_system: Map.fetch!(validated, "source_system"),
           source_id: Map.fetch!(validated, "account_id"),
           name: Map.get(validated, "name"),
           code: Map.get(validated, "code"),
           type: Map.get(validated, "type"),
           sub_type: Map.get(validated, "sub_type"),
           description: Map.get(validated, "description"),
           active: Map.get(validated, "active", true),
           slot: Map.get(validated, "slot"),
           subsidiary_id: Map.get(validated, "subsidiary_id")
         }}

      {:error, errors} ->
        {:error, {:invalid_payload, errors}}
    end
  end

  defp update_attrs(params) do
    %{}
    |> maybe_put(:name, params["name"])
    |> maybe_put(:code, params["code"])
    |> maybe_put(:type, params["type"])
    |> maybe_put(:sub_type, params["sub_type"])
    |> maybe_put(:description, params["description"])
    |> maybe_put(:active, Map.get(params, "active", params["is_active"]))
    |> maybe_put(:metadata, params["metadata"])
    |> maybe_put(:slot, params["slot"])
    |> maybe_put(:subsidiary_id, params["subsidiary_id"])
    |> maybe_put(:parent_account_id, params["parent_account_id"])
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp put_default_account_id(params, source_system) do
    if Map.get(params, "account_id") in [nil, ""] do
      Map.put(params, "account_id", generated_account_id(source_system))
    else
      params
    end
  end

  defp generated_account_id(_source_system), do: Ash.UUID.generate()
end
