# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.TransitionPlanner.ReadSet do
  @moduledoc """
  Builds the deterministic dependency boundary for a transition plan.

  The planner intentionally records both broad manifest component hashes and
  the precise accounts and dimensions visible in the resulting state. Broad
  dependencies can cause conservative invalidation, but never stale approval.
  """

  alias Backfill.LedgerCI.{CanonicalJSON, TransitionPlanner}

  @spec build([map()], [map()], [map()], [map()]) :: map()
  def build(versions, bundles, runs, entries) do
    %{
      "schema_version" => 1,
      "versions" => versions(versions, runs),
      "manifests" => manifests(bundles),
      "policies" => policies(bundles),
      "account_ids" => account_ids(entries),
      "dimensions" => dimensions(entries),
      "period_locks" => period_locks(bundles),
      "posting_rule_ids" => snapshot_ids(bundles, "posting_rules"),
      "item_assignment_ids" => snapshot_ids(bundles, "item_account_assignments"),
      "exchange_rate_ids" => snapshot_ids(bundles, "exchange_rates")
    }
  end

  @spec fingerprint(map()) :: String.t()
  def fingerprint(read_set), do: CanonicalJSON.sha256(read_set)

  defp versions(hypothetical_versions, runs) do
    hypothetical =
      Enum.map(hypothetical_versions, fn version ->
        %{
          "kind" => "hypothetical",
          "document_id" => TransitionPlanner.get(version, :document_id),
          "version_id" => TransitionPlanner.get(version, :id),
          "payload_hash" => TransitionPlanner.get(version, :payload_hash),
          "parent_version_id" => TransitionPlanner.get(version, :parent_version_id)
        }
      end)

    bases =
      runs
      |> Enum.map(fn run ->
        %{
          "kind" => "base",
          "document_id" => TransitionPlanner.get(run, :canonical_document_id),
          "version_id" => TransitionPlanner.get(run, :canonical_document_version_id),
          "payload_hash" =>
            TransitionPlanner.get(run, :canonical_document_version_hash) ||
              TransitionPlanner.get(run, :payload_hash)
        }
      end)

    (hypothetical ++ bases)
    |> Enum.uniq()
    |> Enum.sort_by(&CanonicalJSON.encode!/1)
  end

  defp manifests(bundles) do
    bundles
    |> Enum.map(fn bundle ->
      manifest = TransitionPlanner.get(bundle, :manifest) || %{}

      %{
        "composite_hash" => TransitionPlanner.get(manifest, :composite_hash),
        "config_hash" => TransitionPlanner.get(manifest, :config_hash),
        "code_hash" => TransitionPlanner.get(manifest, :code_hash),
        "clock_hash" => TransitionPlanner.get(manifest, :clock_hash),
        "schema_version" => TransitionPlanner.get(manifest, :schema_version)
      }
    end)
    |> Enum.uniq()
    |> Enum.sort_by(&CanonicalJSON.encode!/1)
  end

  defp policies(bundles) do
    bundles
    |> Enum.map(fn bundle ->
      policy = TransitionPlanner.get(bundle, :policy_meta) || %{}
      manifest = TransitionPlanner.get(bundle, :manifest) || %{}
      code = TransitionPlanner.get(manifest, :code_component) || %{}
      module_component = TransitionPlanner.get(code, :policy_module) || %{}

      %{
        "exclusive" => TransitionPlanner.get(policy, :exclusive),
        "id" => TransitionPlanner.get(policy, :id),
        "module" => policy |> TransitionPlanner.get(:module) |> inspect_module(),
        "module_digest" => TransitionPlanner.get(module_component, :digest),
        "priority" => TransitionPlanner.get(policy, :priority)
      }
    end)
    |> Enum.uniq()
    |> Enum.sort_by(&CanonicalJSON.encode!/1)
  end

  defp inspect_module(nil), do: nil
  defp inspect_module(module), do: inspect(module)

  defp account_ids(entries) do
    entries
    |> Enum.flat_map(fn entry ->
      entry
      |> TransitionPlanner.get(:lines)
      |> List.wrap()
      |> Enum.map(&TransitionPlanner.get(&1, :account_id))
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp dimensions(entries) do
    entries
    |> Enum.flat_map(fn entry ->
      entry_dimensions = [TransitionPlanner.get(entry, :dimensions) || %{}]

      line_dimensions =
        entry
        |> TransitionPlanner.get(:lines)
        |> List.wrap()
        |> Enum.map(&(TransitionPlanner.get(&1, :dimensions) || %{}))

      entry_dimensions ++ line_dimensions
    end)
    |> Enum.reject(&(map_size(&1) == 0))
    |> Enum.uniq()
    |> Enum.sort_by(&CanonicalJSON.encode!/1)
  end

  defp period_locks(bundles) do
    bundles
    |> Enum.map(&period_lock/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort_by(&CanonicalJSON.encode!/1)
  end

  defp period_lock(bundle) do
    config = TransitionPlanner.get(bundle, :execution_config) || %{}
    manifest = TransitionPlanner.get(bundle, :manifest) || %{}
    component = TransitionPlanner.get(manifest, :config_component) || %{}

    TransitionPlanner.get(config, :period_lock) || TransitionPlanner.get(component, :period_lock)
  end

  defp snapshot_ids(bundles, component_key) do
    bundles
    |> Enum.flat_map(fn bundle ->
      manifest = TransitionPlanner.get(bundle, :manifest) || %{}
      component = TransitionPlanner.get(manifest, :config_component) || %{}

      component
      |> TransitionPlanner.get(component_key)
      |> List.wrap()
      |> Enum.map(&TransitionPlanner.get(&1, :id))
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end
end
