# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TenantContext do
  @moduledoc """
  Central helper for setting the current tenant across Repo (RLS) and Ash queries.

  Use `with/2` around any boundary that needs tenant scoping. The helper also exposes
  `attach/2` to stamp tenants onto Ash queries/changesets when needed.
  """

  @behaviour Reactor.Middleware
  alias Ash.{Changeset, Query}
  alias Backfill.Repo

  @doc """
  Executes `fun` with the given `tenant_id` set on the Repo connection and process dictionary.
  """
  def with(tenant_id, fun)
      when (is_binary(tenant_id) or is_nil(tenant_id)) and is_function(fun, 0) do
    if Repo.in_transaction?() do
      Repo.with_tenant(tenant_id, fun)
    else
      previous = current()

      try do
        put(tenant_id)
        fun.()
      after
        put(previous)
      end
    end
  end

  # Reactor calls this pair only when spawning an asynchronous step. The child
  # selects its own pooled connection and never inherits the parent's locks.
  @impl Reactor.Middleware
  def get_process_context, do: current()

  @impl Reactor.Middleware
  def set_process_context(tenant_id) do
    put(tenant_id)
    :ok
  end

  @doc """
  Sets the tenant context for the caller.
  """
  def put(nil), do: clear()

  def put(tenant_id) when is_binary(tenant_id) do
    if Repo.in_transaction?(), do: Repo.put_tenant(tenant_id)
    Process.put(:current_tenant, tenant_id)
    tenant_id
  end

  @doc """
  Clears the tenant context for the caller.
  """
  def clear do
    Process.delete(:current_tenant)

    if Repo.in_transaction?() do
      # The statement that triggered this cleanup may have aborted the
      # transaction. PostgreSQL clears SET LOCAL when that transaction ends.
      Repo.clear_tenant(:cleanup)
    end

    :ok
  end

  @doc """
  Returns the tenant currently set on the process (if any).
  """
  def current, do: Process.get(:current_tenant)

  @doc """
  Attaches tenant information to an Ash query/changeset when needed.
  Falls back to the current tenant if none is provided.
  """
  def attach(resource, tenant_id \\ current())
  def attach(resource, nil), do: resource
  def attach(%Query{} = query, tenant_id), do: Query.set_tenant(query, tenant_id)
  def attach(%Changeset{} = changeset, tenant_id), do: Changeset.set_tenant(changeset, tenant_id)
end
