# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.Context do
  @moduledoc """
  Helper module for setting up context (like tenancy) in Oban workers.

  Provides functions for managing tenant context in worker processes:
  - `current_tenant/0` - Get current tenant ID
  - `with_tenant/2` - Execute function with temporary tenant context
  """
  alias Backfill.Repo

  @doc """
  Returns the current tenant ID from the database RLS context.

  Returns `nil` if no tenant context is set or the PostgreSQL setting is empty.

  ## Examples

      iex> with_tenant("abc-123", &current_tenant/0)
      "abc-123"

  """
  def current_tenant, do: Repo.current_tenant_id()

  @doc """
  Executes a function with a temporary tenant context.

  Sets the tenant context before executing the function, then restores
  the previous tenant context afterward (even if the function raises).

  ## Examples

      iex> with_tenant("tenant-123", fn ->
      ...>   # Code here runs with tenant-123 context
      ...>   Repo.all(Invoice)
      ...> end)

      iex> with_tenant(nil, fn ->
      ...>   # Code here runs with no tenant context (cleared)
      ...>   Repo.query!("SELECT 1")
      ...> end)

  """
  def with_tenant(tenant_id, fun) when is_function(fun, 0) do
    Repo.with_tenant(tenant_id, fun)
  end
end
