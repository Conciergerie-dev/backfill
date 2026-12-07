# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Preparations.EnsureRlsTenant do
  @moduledoc """
  Carries the final read tenant to the database operation. Keeping this as a
  before-action hook also retains Ash's streamed fallback for bulk mutations
  that must execute the resource's read hooks.
  """
  use Ash.Resource.Preparation

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      Ash.Query.set_context(query, %{data_layer: %{rls_tenant: query.tenant}})
    end)
  end
end
