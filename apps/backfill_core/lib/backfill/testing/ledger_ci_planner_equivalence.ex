# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.LedgerCIPlannerEquivalence do
  @moduledoc """
  Compares speculative transition plans with normal policy-engine execution.

  Each independent canonical version is evaluated in a rolled-back scratch
  transaction. Its ancestors are replayed normally, the planner consumes the
  resulting persisted baseline, and the candidate is then run through the real
  engine. Cross-document cascades are never approximated; the harness proves
  that they request a full LedgerCI certification replay.
  """

  import Ecto.Query

  alias Backfill.LedgerCI.{SemanticHash, SnapshotTransaction, TransitionPlanner}
  alias Backfill.LedgerCI.TransitionPlanner.Preparation
  alias Backfill.Policies.{Engine, Transition}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, PolicyRun, QuarantineRecord}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.TenantContext

  @cascade_document_types [
    "payment",
    "finance.payment",
    "bill_payment",
    "finance.bill_payment"
  ]
  @cross_document_keys ["allocations", "applications", "applied_documents", "applied_to"]

  @doc "Runs planner/engine equivalence checks for an existing corpus tenant."
  @spec verify(Ecto.UUID.t()) :: {:ok, map()} | {:error, term(), map()}
  def verify(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      versions = load_versions(tenant_id)
      versions_by_id = Map.new(versions, &{&1.id, &1})
      {cascades, independent} = Enum.split_with(versions, &cascade?/1)

      with {:ok, cases} <- verify_independent(independent, versions_by_id, tenant_id),
           {:ok, escalations} <- verify_cascades(cascades) do
        {:ok,
         %{
           scratch_mode: :rolled_back_database_transaction,
           independent_case_count: length(cases),
           cascade_count: length(escalations),
           cases: cases,
           cascades: escalations
         }}
      else
        {:error, reason, evidence} ->
          {:error, reason,
           %{
             scratch_mode: :rolled_back_database_transaction,
             independent_case_count: length(Map.get(evidence, :cases, [])),
             cascade_count: length(Map.get(evidence, :cascades, [])),
             cases: Map.get(evidence, :cases, []),
             cascades: Map.get(evidence, :cascades, []),
             failure: Map.get(evidence, :failure)
           }}
      end
    end)
  end

  defp verify_independent(versions, versions_by_id, tenant_id) do
    versions
    |> Enum.sort_by(&version_sort_key(&1, versions_by_id))
    |> Enum.reduce_while({:ok, []}, fn version, {:ok, cases} ->
      case scratch_case(version, versions_by_id, tenant_id) do
        {:ok, evidence} ->
          {:cont, {:ok, [evidence | cases]}}

        {:error, reason, failure} ->
          {:halt, {:error, reason, %{cases: Enum.reverse(cases), failure: failure}}}
      end
    end)
    |> case do
      {:ok, cases} -> {:ok, Enum.reverse(cases)}
      error -> error
    end
  end

  defp scratch_case(version, versions_by_id, tenant_id) do
    result =
      Transition.with_document_lock(tenant_id, version.document_id, fn ->
        SnapshotTransaction.run(fn -> run_scratch_case(version, versions_by_id, tenant_id) end)
      end)

    case result do
      {:error, {:equivalence_passed, evidence}} ->
        {:ok, evidence}

      {:error, {:equivalence_failed, evidence}} ->
        {:error, :planner_engine_mismatch, evidence}

      {:error, {:setup_failed, reason}} ->
        {:error, {:equivalence_setup_failed, reason}, %{version_id: version.id, reason: reason}}

      {:error, reason} ->
        {:error, {:equivalence_transaction_failed, reason},
         %{version_id: version.id, reason: reason}}
    end
  end

  defp run_scratch_case(version, versions_by_id, tenant_id) do
    Repo.put_tenant(tenant_id)
    clear_derived_output(tenant_id)
    quarantine_before = quarantine_count(tenant_id)

    with :ok <- replay_ancestors(version, versions_by_id),
         {runs, entries} <- load_document_state(version, tenant_id),
         {:ok, bundles} <- Preparation.prepare(version),
         :ok <- require_resolved_policies(bundles),
         {:ok, plan} <- TransitionPlanner.plan_transition(version, bundles, runs, entries, []),
         :planned <- plan.status,
         {:ok, engine_results} <- Engine.run_for_canonical(version) do
      finish_scratch_case(version, tenant_id, quarantine_before, bundles, plan, engine_results)
    else
      {:error, reason} -> Repo.rollback({:setup_failed, reason})
      other -> Repo.rollback({:setup_failed, other})
    end
  end

  defp finish_scratch_case(
         version,
         tenant_id,
         quarantine_before,
         bundles,
         plan,
         engine_results
       ) do
    {_actual_runs, actual_entries} = load_document_state(version, tenant_id)
    actual_quarantine_count = quarantine_count(tenant_id) - quarantine_before

    actual_hash =
      actual_entries
      |> semantic_entries(runs_for_document(version, tenant_id))
      |> SemanticHash.hash()

    planned_outcomes = normalize_planned_outcomes(plan.policy_outcomes)

    {actual_outcomes, outcome_pairing_error} =
      case normalize_engine_outcomes(engine_results, bundles) do
        {:ok, outcomes} -> {outcomes, nil}
        {:error, reason} -> {[], reason}
      end

    evidence = %{
      version_id: version.id,
      document_id: version.document_id,
      document_type: version.document_type,
      policy_ids: Enum.map(bundles, & &1.policy_meta.id),
      planned_semantic_hash: plan.semantic_hash,
      actual_semantic_hash: actual_hash,
      planned_outcomes: planned_outcomes,
      actual_outcomes: actual_outcomes,
      outcome_pairing_error: outcome_pairing_error,
      planned_quarantine_count: length(plan.quarantine_outcomes),
      actual_quarantine_count: actual_quarantine_count
    }

    equivalent? =
      is_nil(outcome_pairing_error) and plan.semantic_hash == actual_hash and
        planned_outcomes == actual_outcomes and
        length(plan.quarantine_outcomes) == actual_quarantine_count

    status = if equivalent?, do: :equivalence_passed, else: :equivalence_failed
    Repo.rollback({status, evidence})
  end

  defp verify_cascades(versions) do
    Enum.reduce_while(versions, {:ok, []}, fn version, {:ok, evidence} ->
      with {:ok, bundles} <- Preparation.prepare(version, preview?: false),
           {:ok, plan} <- TransitionPlanner.plan_transition(version, bundles, [], [], []),
           :requires_expanded_review <- plan.status do
        cascade = %{
          version_id: version.id,
          document_id: version.document_id,
          document_type: version.document_type,
          escalated_to: :expanded_review,
          reasons: plan.escalations
        }

        {:cont, {:ok, [cascade | evidence]}}
      else
        other ->
          {:halt,
           {:error, {:cascade_not_escalated, version.id, other},
            %{cascades: Enum.reverse(evidence), failure: %{version_id: version.id}}}}
      end
    end)
    |> case do
      {:ok, evidence} -> {:ok, Enum.reverse(evidence)}
      error -> error
    end
  end

  defp replay_ancestors(version, versions_by_id) do
    version
    |> ancestors(versions_by_id, [])
    |> Enum.reduce_while(:ok, fn ancestor, :ok ->
      case replay_ancestor(ancestor) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp replay_ancestor(ancestor) do
    case Engine.run_for_canonical(ancestor) do
      {:ok, results} when is_list(results) ->
        if Enum.all?(results, &match?({:ok, _result}, &1)),
          do: :ok,
          else: {:error, {:ancestor_replay_failed, ancestor.id, results}}

      other ->
        {:error, {:ancestor_replay_failed, ancestor.id, other}}
    end
  end

  defp ancestors(%{parent_version_id: nil}, _versions_by_id, ancestors),
    do: ancestors

  defp ancestors(version, versions_by_id, ancestors) do
    case Map.fetch(versions_by_id, version.parent_version_id) do
      {:ok, parent} -> ancestors(parent, versions_by_id, [parent | ancestors])
      :error -> ancestors
    end
  end

  defp load_versions(tenant_id) do
    CanonicalVersion
    |> where([version], version.tenant_id == ^tenant_id)
    |> Repo.all()
  end

  defp load_document_state(version, tenant_id) do
    runs = runs_for_document(version, tenant_id)

    entries =
      JournalEntry
      |> where(
        [entry],
        entry.tenant_id == ^tenant_id and
          entry.canonical_document_id == ^version.document_id
      )
      |> Repo.all()
      |> Ash.load!(:lines, tenant: tenant_id, authorize?: false)

    {runs, entries}
  end

  defp runs_for_document(version, tenant_id) do
    PolicyRun
    |> where(
      [run],
      run.tenant_id == ^tenant_id and
        run.canonical_document_id == ^version.document_id
    )
    |> Repo.all()
  end

  defp semantic_entries(entries, runs) do
    runs_by_id = Map.new(runs, &{&1.id, &1})
    entries_by_id = Map.new(entries, &{&1.id, &1})

    entries
    |> Enum.reject(&(&1.status == :superseded))
    |> Enum.map(fn entry ->
      policy_run = Map.fetch!(runs_by_id, entry.policy_id)

      opts =
        case entry.reverses_entry_id do
          nil ->
            []

          original_id ->
            original = Map.fetch!(entries_by_id, original_id)
            original_run = Map.fetch!(runs_by_id, original.policy_id)
            [reversal_of: stable_lineage(original_run)]
        end

      SemanticHash.from_journal_entry(entry, policy_run, opts)
    end)
  end

  defp stable_lineage(run) do
    %{
      document_id: run.canonical_document_id,
      document_version_id: run.canonical_document_version_id,
      policy_id: run.policy_id
    }
  end

  defp normalize_planned_outcomes(outcomes) do
    outcomes
    |> Enum.map(&{&1.policy_id, &1.outcome})
    |> Enum.sort()
  end

  defp normalize_engine_outcomes(results, bundles) when is_list(results) and is_list(bundles) do
    if length(results) == length(bundles) do
      {:ok,
       bundles
       |> Enum.zip(results)
       |> Enum.map(fn {bundle, result} -> {bundle.policy_meta.id, engine_outcome(result)} end)
       |> Enum.sort()}
    else
      {:error,
       {:policy_result_count_mismatch,
        %{expected_policy_count: length(bundles), actual_result_count: length(results)}}}
    end
  end

  defp normalize_engine_outcomes(results, bundles) do
    {:error,
     {:invalid_policy_result_collection,
      %{expected_policies: inspect(bundles), actual_results: inspect(results)}}}
  end

  defp engine_outcome({:ok, %PolicyRun{status: :completed}}), do: :completed
  defp engine_outcome({:ok, :no_lines}), do: :no_lines
  defp engine_outcome({:ok, :already_processed}), do: :already_processed
  defp engine_outcome({:ok, :skipped_unapproved}), do: :skipped_unapproved
  defp engine_outcome({:error, _reason}), do: :failed
  defp engine_outcome(other), do: {:unexpected, inspect(other)}

  defp require_resolved_policies([]), do: {:error, :no_applicable_policies}
  defp require_resolved_policies(_bundles), do: :ok

  defp clear_derived_output(tenant_id) do
    Repo.delete_all(from(v in Backfill.Policies.AppliedVoid, where: v.tenant_id == ^tenant_id))
    Repo.delete_all(from(entry in JournalEntry, where: entry.tenant_id == ^tenant_id))
    Repo.delete_all(from(run in PolicyRun, where: run.tenant_id == ^tenant_id))
  end

  defp quarantine_count(tenant_id) do
    Repo.aggregate(
      from(record in QuarantineRecord, where: record.tenant_id == ^tenant_id),
      :count,
      :id
    )
  end

  defp cascade?(version) do
    payload = version.payload || %{}

    version.version_type in [:tombstone, "tombstone"] or
      version.document_type in @cascade_document_types or
      Enum.any?(@cross_document_keys, fn key ->
        case Map.get(payload, key) do
          nil -> false
          [] -> false
          value when is_map(value) -> map_size(value) > 0
          _value -> true
        end
      end)
  end

  defp version_sort_key(version, versions_by_id) do
    {version_depth(version, versions_by_id), version.document_id, version.id}
  end

  defp version_depth(%{parent_version_id: nil}, _versions_by_id), do: 0

  defp version_depth(version, versions_by_id) do
    case Map.fetch(versions_by_id, version.parent_version_id) do
      {:ok, parent} -> 1 + version_depth(parent, versions_by_id)
      :error -> 0
    end
  end
end
