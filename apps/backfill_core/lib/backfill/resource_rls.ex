# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ResourceRls do
  @moduledoc """
  Adds row-level security tenant context to an Ash resource.

  Use this in any resource backed by a Postgres table with FORCE ROW LEVEL
  SECURITY enabled. It adds:

  - A `before_action` change on mutations (create/update/destroy) that calls
    `set_config('app.current_tenant', tenant_id, true)` inside the mutation's
    transaction.
  - Reads take their tenant from the Ash data-layer query. The Repo applies it
    on the connection running the query.

  ## Usage

      defmodule MyResource do
        use Ash.Resource, ...
        use Backfill.ResourceRls

        # ... rest of resource
      end
  """

  defmacro __using__(_opts) do
    quote do
      changes do
        change(Backfill.Changes.SetRlsTenant)
      end

      preparations do
        prepare(Backfill.Preparations.EnsureRlsTenant)
      end
    end
  end
end
