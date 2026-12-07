# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.TenantAdmin do
  @moduledoc """
  Ash policy check that verifies the actor is a tenant admin.

  This check evaluates to `true` if:
  - The actor has `is_system_admin: true` (system bypass)
  - The actor has `role: :admin`
  - The actor has `tenant_user.role: :admin`

  ## Usage

  In an Ash resource policy:

      policies do
        policy action_type([:create, :update, :destroy]) do
          authorize_if(Backfill.Checks.TenantAdmin)
        end
      end

  Or with the function form:

      authorize_if({Backfill.Checks.TenantAdmin, []})
  """

  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts) do
    "actor is a tenant admin"
  end

  @impl true
  def match?(nil, _context, _opts), do: false

  def match?(%{is_system_admin: true}, _context, _opts), do: true

  def match?(%{role: :admin}, _context, _opts), do: true

  def match?(%{tenant_user: %{role: :admin}}, _context, _opts), do: true

  def match?(_actor, _context, _opts), do: false
end
