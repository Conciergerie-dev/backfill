# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ResourcePolicy do
  @moduledoc """
  Adds standard authorization policies to an Ash resource.

  Injects a `policies` block that:

  - Bypasses authorization for system actors (`is_system_admin: true`)
  - Allows reads for actors with the configured read permission
  - Allows writes for actors with the configured write permission

  ## Usage

      # Default (finance:read / finance:write):
      use Backfill.ResourcePolicy

      # Custom permission domain:
      use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

      # Own-row update actions provide their own policies:
      use Backfill.ResourcePolicy, write_actions: [:create, :destroy]

  ## Options

  - `:read` — permission required for read actions (default `"finance:read"`)
  - `:write` — permission required for create/update/destroy actions (default `"finance:write"`)
  - `:write_actions` — optional explicit action names that require write permission.
    Defaults to all create/update/destroy actions. Use this when specific update
    actions have resource-owned authorization, such as per-user UI state.

  Because all domains use `authorize :when_requested`, these policies only
  run when `actor:` or `authorize?: true` is explicitly passed. Internal
  code paths that use `authorize?: false` are unaffected.
  """

  defmacro __using__(opts) do
    read_perm = Keyword.get(opts, :read, "finance:read")
    write_perm = Keyword.get(opts, :write, "finance:write")
    write_actions = Keyword.get(opts, :write_actions)

    quote do
      policies do
        bypass always() do
          authorize_if(actor_attribute_equals(:is_system_admin, true))
        end

        # Tenant isolation — defense-in-depth alongside RLS
        # FilterCheck expressions can't apply to creates (no data to filter on),
        # so restrict to read/update/destroy. Creates are protected by RLS.
        policy action_type([:read, :update, :destroy]) do
          authorize_if({Backfill.Checks.TenantMatch, []})
        end

        policy action_type(:read) do
          authorize_if({Backfill.Checks.HasPermission, permission: unquote(read_perm)})
        end

        if unquote(write_actions) do
          policy action(unquote(write_actions)) do
            authorize_if({Backfill.Checks.HasPermission, permission: unquote(write_perm)})
          end
        else
          policy action_type([:create, :update, :destroy]) do
            authorize_if({Backfill.Checks.HasPermission, permission: unquote(write_perm)})
          end
        end
      end
    end
  end
end
