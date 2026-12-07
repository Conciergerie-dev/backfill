# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.ComputeVersionChanges do
  @moduledoc """
  Computes and stores the diff summary in the :changes attribute when creating a version.

  This change:
  - Always sets :changes to a map (never nil)
  - Computes diff from parent version when parent_version_id exists
  - Falls back to %{} if parent cannot be loaded (never blocks version creation)
  - Uses safe parent load (only :id and :payload) to minimize overhead
  """

  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Documents.VersionDiff
  alias Backfill.Resources.CanonicalVersion

  require Logger

  @impl true
  def change(changeset, _opts, context) do
    parent_id = Changeset.get_attribute(changeset, :parent_version_id)

    if parent_id do
      # Get tenant from context or from changeset attribute/argument
      tenant =
        Map.get(context, :tenant) ||
          Changeset.get_attribute(changeset, :tenant_id) ||
          Changeset.get_argument(changeset, :tenant_id)

      compute_and_set_changes(changeset, parent_id, tenant)
    else
      # Initial version - explicitly set %{}
      Changeset.force_change_attribute(changeset, :changes, %{})
    end
  end

  defp compute_and_set_changes(changeset, parent_id, tenant) do
    case safe_load_parent(parent_id, tenant) do
      {:ok, parent} ->
        new_payload = Changeset.get_attribute(changeset, :payload)
        changes = VersionDiff.compute_summary(parent.payload, new_payload)
        Changeset.force_change_attribute(changeset, :changes, changes)

      {:error, reason} ->
        # Parent unavailable - log and fall back to %{}
        Logger.warning(
          "ComputeVersionChanges: Could not load parent version #{parent_id}: #{inspect(reason)}"
        )

        Changeset.force_change_attribute(changeset, :changes, %{})
    end
  end

  # Load only :id and :payload to minimize overhead
  defp safe_load_parent(id, tenant) do
    opts =
      [load: [], authorize?: false]
      |> maybe_add_tenant(tenant)

    case Ash.get(CanonicalVersion, id, opts) do
      {:ok, %CanonicalVersion{payload: payload} = version} when is_map(payload) ->
        {:ok, version}

      {:ok, _version} ->
        {:error, :missing_payload}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_add_tenant(opts, nil), do: opts
  defp maybe_add_tenant(opts, tenant), do: Keyword.put(opts, :tenant, tenant)
end
