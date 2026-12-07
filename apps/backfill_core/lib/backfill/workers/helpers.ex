# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.Helpers do
  @moduledoc """
  Shared helper functions used across Oban worker modules.
  """
  import Ash.Query

  alias Backfill.Domains.Platform
  alias Backfill.Resources.TenantConnection

  @doc """
  Fetches a tenant by ID, returning `{:ok, tenant}` or `{:error, :tenant_not_found}`.
  """
  def get_tenant(tenant_id) when is_binary(tenant_id) do
    case Platform.get_tenant(tenant_id, tenant: tenant_id, authorize?: false) do
      {:ok, nil} -> {:error, :tenant_not_found}
      {:ok, tenant} -> {:ok, tenant}
      {:error, _} -> {:error, :tenant_not_found}
    end
  end

  def get_tenant(_tenant_id), do: {:error, :tenant_not_found}

  @doc """
  Fetches a tenant connection by connector and connection_id within a tenant.

  Expects a map (or struct) with `:connector`, `:connection_id`, and `:tenant_id` keys.
  """
  def get_connection(%{connector: connector, connection_id: connection_id, tenant_id: tenant_id}) do
    TenantConnection
    |> filter(connector == ^connector and connection_id == ^connection_id)
    |> Ash.read(tenant: tenant_id, authorize?: false)
    |> case do
      {:ok, [conn | _]} -> {:ok, conn}
      {:ok, []} -> {:error, :connection_not_found}
      {:error, _} -> {:error, :connection_not_found}
    end
  end
end
