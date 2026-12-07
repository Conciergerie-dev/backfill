# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectionDefaults do
  @moduledoc false

  import Ash.Query

  alias Ash
  alias Backfill.Resources.TenantConnection

  @api_connector "api"
  @api_connection_ref "default"
  @api_label "API"

  def ensure_api_connection_id!(%{id: tenant_id}), do: ensure_api_connection_id!(tenant_id)

  def ensure_api_connection_id!(tenant_id) when is_binary(tenant_id) do
    existing =
      TenantConnection
      |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
      |> filter(connector == ^@api_connector and connection_id == ^@api_connection_ref)
      |> Ash.read_one!(authorize?: false, tenant: tenant_id)

    case existing do
      %TenantConnection{id: id} ->
        id

      nil ->
        TenantConnection
        |> Ash.Changeset.for_create(:create, %{
          connector: @api_connector,
          connection_id: @api_connection_ref,
          label: @api_label,
          enabled: true,
          config: %{}
        })
        |> Ash.create!(authorize?: false, tenant: tenant_id)
        |> Map.fetch!(:id)
    end
  end

  @doc "Returns the existing tenant API connection without creating side effects."
  def api_connection_id(%{id: tenant_id}), do: api_connection_id(tenant_id)

  def api_connection_id(tenant_id) when is_binary(tenant_id) do
    TenantConnection
    |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
    |> filter(connector == ^@api_connector and connection_id == ^@api_connection_ref)
    |> Ash.read_one(authorize?: false, tenant: tenant_id)
    |> case do
      {:ok, %TenantConnection{id: id}} -> {:ok, id}
      {:ok, nil} -> {:error, :api_connection_required}
      {:error, reason} -> {:error, reason}
    end
  end

  def put_api_connection_id(%{} = payload, tenant) do
    case connection_id(payload) do
      id when is_binary(id) and id != "" ->
        payload

      _ ->
        Map.put(payload, "connection_id", ensure_api_connection_id!(tenant))
    end
  end

  defp connection_id(%{} = payload) do
    Map.get(payload, "connection_id") || Map.get(payload, :connection_id)
  end
end
