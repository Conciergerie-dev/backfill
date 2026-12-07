# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.TenantSetter do
  @moduledoc """
  Sets the request's RLS tenant context from the authenticated native session.

  This plug reads the `current_tenant_id` from conn.assigns (set by UserAuth)
  and stores the tenant context used by RLS-aware Repo queries. The Repo applies
  that scope on each checked-out connection and clears it before returning the
  connection to the pool. Raw SQL callers must use `Backfill.Repo.with_tenant/2`.

  ## Prerequisites

  Must run AFTER `BackfillWeb.Plugs.UserAuth` in the pipeline.

  ## Assigns Set

  - `conn.assigns.current_tenant` - The loaded Tenant struct (or nil)
  - `conn.assigns.actor` - The Ash authorization actor (or nil)

  ## Usage

      pipeline :browser do
        # ... other plugs
        plug BackfillWeb.Plugs.UserAuth
        plug BackfillWeb.Plugs.TenantSetter
      end
  """
  import Plug.Conn

  alias Backfill.Actor
  alias Backfill.TenantContext
  alias Backfill.Tenants

  def init(opts), do: opts

  def call(conn, _opts) do
    tenant_id = conn.assigns[:current_tenant_id]

    if tenant_id do
      TenantContext.put(tenant_id)

      # Load and assign the tenant
      tenant = load_tenant(tenant_id)

      conn
      |> assign(:current_tenant, tenant)
      |> assign(:actor, build_actor(conn, tenant))
      |> register_before_send(fn conn ->
        TenantContext.clear()
        conn
      end)
    else
      TenantContext.clear()

      conn
      |> assign(:current_tenant, nil)
      |> assign(:actor, nil)
    end
  end

  defp build_actor(conn, tenant) do
    user = conn.assigns[:current_user]
    tenant_user = conn.assigns[:current_tenant_user]

    if user && tenant && tenant_user do
      Actor.new(user, tenant, tenant_user)
    end
  end

  defp load_tenant(tenant_id) do
    case Tenants.get_tenant(tenant_id) do
      {:ok, tenant} -> tenant
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
