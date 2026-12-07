# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.TransitionPlanner.Plan do
  @moduledoc """
  Pure result of evaluating hypothetical canonical-version transitions.

  Planned entries and runs use content-derived logical references. Database row
  identifiers, approval-set UUIDs, and timestamps are deliberately absent so
  identical inputs always produce identical plans.
  """

  @type status :: :planned | :requires_expanded_review

  @type t :: %__MODULE__{
          status: status(),
          entries_created: [map()],
          entries_reversed: [map()],
          entries_superseded: [map()],
          policy_outcomes: [map()],
          approval_outcomes: [map()],
          quarantine_outcomes: [map()],
          run_transitions: [map()],
          resulting_runs: [map()],
          resulting_entries: [map()],
          resulting_active_ledger_state: [map()],
          semantic_state: [map()],
          semantic_hash: String.t(),
          semantic_read_set: map(),
          read_set_fingerprint: String.t(),
          invariant_results: [map()],
          escalations: [map()]
        }

  defstruct status: :planned,
            entries_created: [],
            entries_reversed: [],
            entries_superseded: [],
            policy_outcomes: [],
            approval_outcomes: [],
            quarantine_outcomes: [],
            run_transitions: [],
            resulting_runs: [],
            resulting_entries: [],
            resulting_active_ledger_state: [],
            semantic_state: [],
            semantic_hash: nil,
            semantic_read_set: %{},
            read_set_fingerprint: nil,
            invariant_results: [],
            escalations: []
end
