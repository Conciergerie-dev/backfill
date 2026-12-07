# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.DimensionLoader do
  @moduledoc """
  Shared helper for loading active classes and locations.

  Used by document entry forms and report LiveViews to load
  dimension options for SearchableSelect dropdowns.
  """

  alias Backfill.Domains.Ledger
  alias Backfill.NavVisibility

  @doc """
  Loads active classes and locations for a tenant.

  Returns `{classes, locations}` where each is a list of dimension records.
  Returns empty lists on failure.

  When a `%{nav_visibility: _}` tenant struct is passed, respects the
  "dimensions" nav visibility toggle — returns empty lists if dimensions
  are hidden. Pass a raw `tenant_id` binary to skip the visibility check
  (used by reports that always need dimension data).
  """
  def load_classes_and_locations(tenant_or_id, opts \\ [])

  def load_classes_and_locations(%{id: tenant_id, nav_visibility: nav} = _tenant, opts) do
    if NavVisibility.visible?(nav, "dimensions") do
      load_classes_and_locations(tenant_id, opts)
    else
      {[], []}
    end
  end

  def load_classes_and_locations(tenant_id, opts) when is_binary(tenant_id) do
    actor = Keyword.get(opts, :actor)
    classes = load_active(:classes, tenant_id, actor)
    locations = load_active(:locations, tenant_id, actor)
    {classes, locations}
  end

  defp load_active(:classes, tenant_id, actor) do
    case Ledger.list_active_classes(ash_opts(tenant_id, actor)) do
      {:ok, classes} -> classes
      _ -> []
    end
  end

  defp load_active(:locations, tenant_id, actor) do
    case Ledger.list_active_locations(ash_opts(tenant_id, actor)) do
      {:ok, locations} -> locations
      _ -> []
    end
  end

  defp ash_opts(tenant_id, nil), do: [tenant: tenant_id]
  defp ash_opts(tenant_id, actor), do: [tenant: tenant_id, actor: actor]
end
