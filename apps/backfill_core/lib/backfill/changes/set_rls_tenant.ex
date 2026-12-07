# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.SetRlsTenant do
  @moduledoc """
  Ash change that sets the `app.current_tenant` Postgres session variable
  before any mutation (create, update, destroy) on RLS-protected tables.

  This ensures row-level security policies work correctly on non-superuser
  DB connections (staging, production).

  For atomic updates/destroys, the tenant is set by `Repo.on_transaction_begin/1`
  instead (since those have access to the record's tenant_id in the transaction
  metadata).

  Applied via `use Backfill.ResourceRls` on all RLS-protected resources.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      if tenant = changeset.tenant do
        tenant_id = to_string(tenant)
        Backfill.Repo.put_tenant(tenant_id)
      end

      changeset
    end)
  end

  # Atomic operations are handled by Repo.on_transaction_begin/1 which
  # extracts tenant from the transaction metadata (record.tenant_id).
  # Return {:atomic, %{}} to signal atomic compatibility without
  # adding any atomic expressions (empty atomics map).
  @impl true
  def atomic(_changeset, _opts, _context) do
    {:atomic, %{}}
  end
end
