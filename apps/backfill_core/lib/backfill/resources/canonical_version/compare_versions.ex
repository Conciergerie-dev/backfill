# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.CanonicalVersion.CompareVersions do
  @moduledoc """
  Implements the compare_versions action for CanonicalVersion.

  Compares two versions of the same document and returns:
  - Summary: From stored :changes when comparing direct parent→child, otherwise computed
  - Detail: Always computed fresh (field-level and line-level changes)

  Returns error for cross-document comparisons.
  """

  use Ash.Resource.Actions.Implementation

  alias Ash.Error.Changes.InvalidAttribute
  alias Ash.Error.Invalid
  alias Backfill.Documents.VersionDiff
  alias Backfill.Resources.CanonicalVersion

  @impl true
  def run(input, _opts, context) do
    base_id = input.arguments.base_version_id
    target_id = input.arguments.target_version_id
    tenant = Map.get(context, :tenant)

    with {:ok, base} <- load_version(base_id, tenant),
         {:ok, target} <- load_version(target_id, tenant),
         :ok <- validate_same_document(base, target) do
      {:ok, build_comparison(base, target)}
    end
  end

  defp load_version(id, tenant) do
    opts =
      [authorize?: false]
      |> maybe_add_tenant(tenant)

    case Ash.get(CanonicalVersion, id, opts) do
      {:ok, version} ->
        {:ok, version}

      {:error, %Ash.Error.Query.NotFound{}} ->
        {:error,
         Invalid.exception(
           errors: [
             InvalidAttribute.exception(
               field: :version_id,
               message: "Version not found: #{id}"
             )
           ]
         )}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp validate_same_document(base, target) do
    if base.document_id == target.document_id do
      :ok
    else
      {:error,
       Invalid.exception(
         errors: [
           InvalidAttribute.exception(
             field: :document_id,
             message: "Cannot compare versions from different documents"
           )
         ]
       )}
    end
  end

  defp build_comparison(base, target) do
    {summary, used_stored} = get_or_compute_summary(base, target)
    detail = VersionDiff.compute_detail(base.payload, target.payload)

    %{
      base_version: version_info(base),
      target_version: version_info(target),
      comparison: %{
        type: comparison_type(base, target),
        is_direct_parent: target.parent_version_id == base.id,
        used_stored_summary: used_stored
      },
      summary: summary,
      detail: detail
    }
  end

  defp get_or_compute_summary(base, target) do
    # Use stored :changes if target is direct child of base and has stored changes
    if target.parent_version_id == base.id && has_stored_changes?(target.changes) do
      {target.changes, true}
    else
      summary = VersionDiff.compute_summary(base.payload, target.payload)
      {summary, false}
    end
  end

  defp has_stored_changes?(changes) when is_map(changes) and map_size(changes) > 0, do: true
  defp has_stored_changes?(_), do: false

  defp comparison_type(base, target) do
    cond do
      target.parent_version_id == base.id -> "parent"
      base.parent_version_id == target.id -> "child"
      true -> "arbitrary"
    end
  end

  defp version_info(version) do
    %{
      id: version.id,
      recorded_at: version.recorded_at,
      version_type: version.version_type,
      document_status: version.document_status,
      payload_hash: version.payload_hash
    }
  end

  defp maybe_add_tenant(opts, nil), do: opts
  defp maybe_add_tenant(opts, tenant), do: Keyword.put(opts, :tenant, tenant)
end
