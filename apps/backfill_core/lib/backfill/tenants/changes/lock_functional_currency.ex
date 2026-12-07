# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Tenants.Changes.LockFunctionalCurrency do
  @moduledoc "Prevents ordinary functional-currency changes after ledger posting."
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Domains.Ledger

  @impl true
  def change(changeset, _opts, _context) do
    Changeset.before_action(changeset, fn changeset ->
      tenant_id = changeset.data.id

      posted? =
        Ledger.list_journal_entries!(
          authorize?: false,
          tenant: tenant_id,
          query: [filter: [status: :posted], limit: 1]
        ) != []

      if posted? do
        Changeset.add_error(changeset,
          field: :functional_currency,
          message:
            "cannot change after the first posted journal entry; use a controlled conversion"
        )
      else
        changeset
      end
    end)
  end
end
