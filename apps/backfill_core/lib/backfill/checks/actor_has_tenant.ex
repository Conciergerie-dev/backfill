# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.ActorHasTenant do
  @moduledoc """
  Ash policy check that verifies the actor carries tenant context.

  Used on create actions where filter-based tenant checks cannot run.
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts) do
    "actor has tenant context"
  end

  @impl true
  def match?(%{tenant: %{id: tenant_id}}, _context, _opts), do: not is_nil(tenant_id)
  def match?(_, _context, _opts), do: false
end
