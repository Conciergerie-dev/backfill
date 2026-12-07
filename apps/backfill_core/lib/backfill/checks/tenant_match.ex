# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.TenantMatch do
  @moduledoc """
  Ash policy filter check that ensures the resource's tenant matches the actor's tenant.

  Defense-in-depth alongside RLS: even if RLS context is misconfigured,
  this policy prevents cross-tenant access at the Ash authorization layer.

  For reads, adds a `WHERE tenant_id = ?` filter. For writes, validates the
  changeset/record tenant_id matches the actor's tenant.

  System actors (`is_system_admin: true`) bypass this via the `bypass` policy
  in `Backfill.ResourcePolicy` and never reach this check.
  """

  use Ash.Policy.FilterCheck

  @impl true
  def describe(_opts) do
    "resource tenant matches actor's tenant"
  end

  @impl true
  def filter(%{tenant: %{id: tenant_id}}, context, _opts) do
    if Ash.Resource.Info.attribute(context.resource, :tenant_id) do
      expr(tenant_id == ^tenant_id)
    else
      # The Tenant resource itself has no tenant_id — its PK `id` is the tenant identifier
      expr(id == ^tenant_id)
    end
  end

  def filter(_, _context, _opts) do
    # Actor without a tenant — deny (system actors use bypass, never reach here)
    expr(false)
  end
end
