# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.TransitionPlanner.InvariantAdapter do
  @moduledoc """
  Adapts a pure transition plan to the persisted-shape invariant contract.

  Planned rows use content-derived logical references instead of database UUIDs.
  This adapter deterministically projects those references into invariant-local
  identifiers so lifecycle checks can evaluate planned and existing rows together
  without persistence or application reads.
  """

  alias Backfill.LedgerCI.{CanonicalJSON, Invariants, TransitionPlanner}
  alias Backfill.LedgerCI.TransitionPlanner.Plan

  @covered_outcomes MapSet.new(~w(already_processed completed no_lines skipped_unapproved))

  @spec evaluate(Plan.t(), [map()], [map()], map()) :: [Invariants.result()]
  def evaluate(%Plan{} = plan, versions, bundles, context \\ %{})
      when is_list(versions) and is_list(bundles) and is_map(context) do
    tenants_by_document = Map.new(versions, &{get(&1, :document_id), get(&1, :tenant_id)})
    entry_ids_by_ref = Map.new(plan.resulting_entries, &{ref_key(get(&1, :ref)), entry_id(&1)})
    run_ids_by_ref = Map.new(plan.resulting_runs, &{ref_key(get(&1, :ref)), run_id(&1)})

    entries =
      Enum.map(
        plan.resulting_entries,
        &adapt_entry(&1, tenants_by_document, entry_ids_by_ref, run_ids_by_ref)
      )

    policy_runs =
      Enum.map(
        plan.resulting_runs,
        &adapt_run(&1, tenants_by_document, entry_ids_by_ref)
      )

    input = %{
      entries: entries,
      policy_runs: policy_runs,
      empty_policy_run_ids: empty_policy_run_ids(plan, policy_runs),
      accounting_equation_control_points:
        context_value(context, :accounting_equation_control_points, []),
      expected_policy_coverage:
        context_value(context, :expected_policy_coverage, expected_coverage(versions, bundles)),
      candidate_policy_coverage:
        context_value(
          context,
          :candidate_policy_coverage,
          candidate_coverage(plan.policy_outcomes, versions)
        ),
      closed_period_effects:
        context_value(
          context,
          :closed_period_effects,
          closed_period_effects(plan.entries_created, versions, bundles)
        ),
      base_quarantine: context_value(context, :base_quarantine, []),
      candidate_quarantine:
        context_value(context, :candidate_quarantine, plan.quarantine_outcomes),
      first_semantic_hash: context_value(context, :first_semantic_hash, plan.semantic_hash),
      second_semantic_hash: context_value(context, :second_semantic_hash, plan.semantic_hash)
    }

    Invariants.evaluate(input)
  end

  defp adapt_entry(entry, tenants_by_document, entry_ids_by_ref, run_ids_by_ref) do
    lineage = get(entry, :lineage) || %{}
    document_id = get(lineage, :document_id)
    ref = get(entry, :ref)

    %{
      id: entry_id(entry),
      tenant_id: Map.get(tenants_by_document, document_id),
      policy_id: Map.get(run_ids_by_ref, ref_key(get(entry, :run_ref))),
      canonical_document_id: document_id,
      canonical_document_version_id: get(lineage, :document_version_id),
      status: get(entry, :status),
      lineage_kind: :policy_run,
      lineage_key: "planner:" <> stable_ref(ref, "entry"),
      reverses_entry_id:
        resolve_ref(get(entry, :reverses_ref), entry_ids_by_ref) ||
          get(entry, :reverses_entry_id),
      functional_currency: get(entry, :functional_currency),
      primary_transaction_currency: get(entry, :primary_transaction_currency),
      lines: get(entry, :lines)
    }
  end

  defp adapt_run(run, tenants_by_document, entry_ids_by_ref) do
    document_id = get(run, :canonical_document_id)

    %{
      id: run_id(run),
      tenant_id: Map.get(tenants_by_document, document_id),
      policy_id: get(run, :policy_id),
      canonical_document_id: document_id,
      canonical_document_version_id: get(run, :canonical_document_version_id),
      status: get(run, :status),
      journal_entry_id:
        resolve_ref(get(run, :journal_entry_ref), entry_ids_by_ref) ||
          get(run, :journal_entry_id),
      reversal_entry_id:
        resolve_ref(get(run, :reversal_entry_ref), entry_ids_by_ref) ||
          get(run, :reversal_entry_id)
    }
  end

  defp empty_policy_run_ids(plan, policy_runs) do
    no_line_keys =
      plan.policy_outcomes
      |> Enum.filter(&(normalize(get(&1, :outcome)) == "no_lines"))
      |> MapSet.new(fn outcome ->
        {get(outcome, :document_id), get(outcome, :document_version_id), get(outcome, :policy_id)}
      end)

    policy_runs
    |> Enum.filter(fn run ->
      MapSet.member?(no_line_keys, {
        run.canonical_document_id,
        run.canonical_document_version_id,
        run.policy_id
      })
    end)
    |> Enum.map(& &1.id)
  end

  defp expected_coverage(versions, bundles) do
    Enum.flat_map(versions, fn version ->
      Enum.map(bundles_for_version(version, versions, bundles), fn bundle ->
        policy = get(bundle, :policy_meta) || %{}

        %{
          tenant_id: get(version, :tenant_id),
          document_id: get(version, :document_id),
          document_version_id: get(version, :id),
          policy_id: get(policy, :id)
        }
      end)
    end)
  end

  defp candidate_coverage(outcomes, versions) do
    tenant_by_version = Map.new(versions, &{get(&1, :id), get(&1, :tenant_id)})

    outcomes
    |> Enum.filter(&MapSet.member?(@covered_outcomes, normalize(get(&1, :outcome))))
    |> Enum.map(fn outcome ->
      version_id = get(outcome, :document_version_id)

      %{
        tenant_id: Map.get(tenant_by_version, version_id),
        document_id: get(outcome, :document_id),
        document_version_id: version_id,
        policy_id: get(outcome, :policy_id)
      }
    end)
  end

  defp closed_period_effects(entries, versions, bundles) do
    locks_by_version =
      Map.new(versions, fn version ->
        closed_through =
          version
          |> bundles_for_version(versions, bundles)
          |> Enum.map(&period_closed_through/1)
          |> Enum.reject(&is_nil/1)
          |> List.first()

        {get(version, :id), closed_through}
      end)

    entries
    |> Enum.filter(&(normalize(get(&1, :status)) == "posted"))
    |> Enum.flat_map(&closed_period_entry_effect(&1, locks_by_version))
  end

  defp closed_period_entry_effect(entry, locks_by_version) do
    version_id = entry |> get(:lineage) |> get(:document_version_id)

    case {date(get(entry, :effective_date)), date(Map.get(locks_by_version, version_id))} do
      {{:ok, _entry_date}, {:ok, nil}} ->
        []

      {{:ok, entry_date}, {:ok, closed_through}} ->
        if Date.compare(entry_date, closed_through) in [:lt, :eq] do
          [
            %{
              entry_ref: get(entry, :ref),
              effective_date: entry_date,
              closed_through: closed_through
            }
          ]
        else
          []
        end

      {{:error, reason}, _lock} ->
        [%{entry_ref: get(entry, :ref), error: reason}]

      {_entry_date, {:error, reason}} ->
        [%{entry_ref: get(entry, :ref), error: reason}]
    end
  end

  defp bundles_for_version(_version, [_single_version], bundles), do: bundles

  defp bundles_for_version(version, _versions, bundles) do
    version_id = get(version, :id)

    Enum.filter(bundles, fn bundle ->
      get(bundle, :version_id) == version_id or
        get(bundle, :canonical_document_version_id) == version_id
    end)
  end

  defp period_closed_through(bundle) do
    config = get(bundle, :execution_config) || %{}
    manifest = get(bundle, :manifest) || %{}
    component = get(manifest, :config_component) || %{}
    period_lock = get(config, :period_lock) || get(component, :period_lock) || %{}
    get(period_lock, :books_closed_through)
  end

  defp entry_id(entry) do
    get(entry, :id) || stable_ref(get(entry, :ref), "entry")
  end

  defp run_id(run) do
    get(run, :id) || stable_ref(get(run, :ref), "run")
  end

  defp resolve_ref(nil, _ids_by_ref), do: nil
  defp resolve_ref(ref, ids_by_ref), do: Map.get(ids_by_ref, ref_key(ref))

  defp stable_ref(ref, kind), do: "#{kind}:" <> CanonicalJSON.sha256(ref)
  defp ref_key(ref), do: CanonicalJSON.encode!(ref)

  defp context_value(context, key, default) do
    case fetch(context, key) do
      {:ok, value} -> value
      :error -> default
    end
  end

  defp date(nil), do: {:ok, nil}
  defp date(%Date{} = value), do: {:ok, value}

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, parsed} -> {:ok, parsed}
      {:error, _reason} -> {:error, :invalid_closed_period_date}
    end
  end

  defp date(_value), do: {:error, :invalid_closed_period_date}

  defp normalize(value) when is_atom(value), do: Atom.to_string(value)
  defp normalize(value), do: value

  defp fetch(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> {:ok, value}
      :error -> Map.fetch(map, Atom.to_string(key))
    end
  end

  defp get(nil, _key), do: nil
  defp get(map, key), do: TransitionPlanner.get(map, key)
end
