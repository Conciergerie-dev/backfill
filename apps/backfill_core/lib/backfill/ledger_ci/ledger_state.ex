# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.LedgerState do
  @moduledoc """
  Query-free ledger input shared by speculative and branch-backed comparisons.

  Financial entries are compared by semantic hash. Lifecycle state,
  proposed entries, policy outcomes, and quarantine outcomes are hashed on a
  separate plane so a posting-state change cannot hide behind equal accounting
  lines.
  """

  alias Backfill.LedgerCI.{CanonicalJSON, SemanticHash}

  @type t :: %__MODULE__{
          financial_entries: [map()],
          proposed_entries: [map()],
          policy_outcomes: [map()],
          quarantines: [map()],
          accounts: map() | [map()],
          manifests: [map()],
          period_lock: map()
        }

  defstruct financial_entries: [],
            proposed_entries: [],
            policy_outcomes: [],
            quarantines: [],
            accounts: %{},
            manifests: [],
            period_lock: %{}

  @doc "Builds a ledger state from atom- or string-keyed input."
  @spec new(map() | keyword()) :: t()
  def new(attrs \\ %{}) do
    attrs = if is_list(attrs), do: Map.new(attrs), else: attrs

    %__MODULE__{
      financial_entries: get(attrs, :financial_entries, []),
      proposed_entries: get(attrs, :proposed_entries, []),
      policy_outcomes: get(attrs, :policy_outcomes, []),
      quarantines: get(attrs, :quarantines, []),
      accounts: get(attrs, :accounts, %{}),
      manifests: get(attrs, :manifests, []),
      period_lock: get(attrs, :period_lock, %{})
    }
  end

  @doc "Hashes only financial meaning, excluding lifecycle and generated metadata."
  @spec financial_semantic_hash(t()) :: String.t()
  def financial_semantic_hash(%__MODULE__{financial_entries: entries}) do
    SemanticHash.hash(entries)
  end

  @doc "Hashes lifecycle, proposal, policy-outcome, and quarantine meaning."
  @spec outcome_hash(t()) :: String.t()
  def outcome_hash(%__MODULE__{} = state) do
    CanonicalJSON.sha256(%{
      "entry_lifecycle" => lifecycle_entries(state.financial_entries, "financial"),
      "proposed_entries" => lifecycle_entries(state.proposed_entries, "proposed"),
      "policy_outcomes" =>
        stable_maps(state.policy_outcomes, [
          :document_id,
          :document_version_id,
          :policy_id,
          :outcome,
          :reason,
          :posting_mode,
          :journal_entry_lineage
        ]),
      "quarantines" =>
        stable_maps(state.quarantines, [
          :workflow,
          :reason,
          :payload_hash,
          :status,
          :occurrence_count
        ])
    })
  end

  defp lifecycle_entries(entries, plane) do
    entries
    |> Enum.map(fn entry ->
      [semantic_entry] = SemanticHash.canonicalize([entry])

      %{
        "plane" => plane,
        "semantic_hash" => SemanticHash.hash([semantic_entry]),
        "lineage" => semantic_entry["lineage"],
        "status" => get(entry, :status),
        "approval_status" => get(entry, :approval_status),
        "posting_mode" => get(entry, :posting_mode)
      }
    end)
    |> sort_canonical()
  end

  defp stable_maps(values, fields) do
    values
    |> Enum.map(fn value ->
      Map.new(fields, fn field -> {Atom.to_string(field), get(value, field)} end)
    end)
    |> sort_canonical()
  end

  defp sort_canonical(values), do: Enum.sort_by(values, &CanonicalJSON.encode!/1)

  defp get(map, key, default \\ nil) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key), default)
    end
  end
end
