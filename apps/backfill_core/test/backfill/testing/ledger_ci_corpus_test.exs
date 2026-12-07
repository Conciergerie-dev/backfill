# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.LedgerCICorpusTest do
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Backfill.Ledger.PeriodLock
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.TenantContext
  alias Backfill.Test.TenantRecords
  alias Backfill.Testing.{Company, InputResolver, JsonSchema, LedgerCICorpus, Paths, StepAdapter}

  test "generates schema-valid deterministic corpora at three sizes" do
    for size <- LedgerCICorpus.sizes() do
      first = LedgerCICorpus.scenario(size)
      second = LedgerCICorpus.scenario(size)

      assert first.data == second.data
      assert first.hash == second.hash
      assert :ok = JsonSchema.validate(first.data, Paths.scenario_schema_path())
      refute inspect(first.data) =~ "${run.id}"

      counts = LedgerCICorpus.fixture_counts(size)
      step_uses = Enum.map(first.data["steps"], & &1["use"])

      assert counts.invoice_corrections == 1
      assert counts.expense_corrections == 1
      assert counts.partial_payments == 1
      assert counts.expected_quarantines == 1
      assert counts.closed_periods == 1
      assert counts.closed_period_rejections == 1
      assert counts.foreign_currency_documents == 1
      assert counts.tombstones == 1
      assert Enum.count(step_uses, &(&1 == "expense.record")) == counts.dimensioned_expenses
      assert "period.close" in step_uses
      assert "journal_entry.expect_closed_period" in step_uses
      assert "exchange_rate.record" in step_uses
      assert "document.tombstone" in step_uses
      assert "payment.record" in step_uses
    end

    assert LedgerCICorpus.fixture_counts(:small).canonical_versions <
             LedgerCICorpus.fixture_counts(:medium).canonical_versions

    assert LedgerCICorpus.fixture_counts(:medium).canonical_versions <
             LedgerCICorpus.fixture_counts(:large).canonical_versions
  end

  @tag :ledger_ci_replay
  test "small corpus hashes identically after clearing and force-replaying policy output" do
    evidence_dir =
      Path.join(System.tmp_dir!(), "ledger-ci-corpus-#{System.unique_integer([:positive])}")

    assert {:ok, result} =
             LedgerCICorpus.verify(:small,
               run_id: "00000000-0000-0000-0000-0000000000e0",
               evidence_dir: evidence_dir
             )

    replay = result.ledger_ci
    tenant = result.context.tenant

    assert replay.before_hash == replay.after_hash
    assert replay.before_entry_count == replay.after_entry_count
    assert replay.before_entry_count > 0
    assert replay.deleted.journal_entries > 0
    assert replay.deleted.policy_runs > 0
    assert replay.version_count == LedgerCICorpus.fixture_counts(:small).canonical_versions
    assert Enum.all?(replay.replay_summaries, &(&1.errors == 0))

    correction_result = result.context.aliases["dimensioned_expense_0001_correction"]

    correction_mutation =
      TenantRecords.get!(tenant.id, CanonicalMutation, correction_result.mutation_id)

    assert correction_mutation.operation == :replace
    assert correction_mutation.expected_base_version_id
    assert correction_mutation.expected_base_content_hash

    {correction_step, correction_index} =
      result.context.scenario.data["steps"]
      |> Enum.with_index(1)
      |> Enum.find(fn {step, _index} ->
        step["as"] == "dimensioned_expense_0001_correction"
      end)

    correction_input = InputResolver.resolve_step!(correction_step, result.context)

    mutation_count =
      TenantRecords.count(tenant.id, CanonicalMutation)

    version_count =
      TenantRecords.count(tenant.id, CanonicalVersion)

    assert {:ok, retried_correction} =
             TenantContext.with(tenant.id, fn ->
               StepAdapter.run(
                 "expense.record",
                 correction_input,
                 result.context,
                 step_index: correction_index
               )
             end)

    assert retried_correction.mutation_id == correction_mutation.id

    assert TenantRecords.count(tenant.id, CanonicalMutation) == mutation_count

    assert TenantRecords.count(tenant.id, CanonicalVersion) == version_count

    equivalence = replay.planner_equivalence
    assert equivalence.scratch_mode == :rolled_back_database_transaction
    assert equivalence.independent_case_count == 7
    assert equivalence.cascade_count == 2

    assert Enum.all?(equivalence.cases, fn check ->
             check.planned_semantic_hash == check.actual_semantic_hash and
               check.planned_outcomes == check.actual_outcomes and
               check.planned_quarantine_count == check.actual_quarantine_count
           end)

    assert Enum.all?(equivalence.cascades, &(&1.escalated_to == :expanded_review))

    assert Enum.any?(equivalence.cascades, fn cascade ->
             Enum.any?(cascade.reasons, &(&1.code == :tombstone_lifecycle))
           end)

    assert PeriodLock.closed_through(tenant.id) == ~D[2026-05-31]
    assert result.context.aliases["closed_period_rejection"].entry_date == "2026-05-30"

    assert TenantRecords.count(tenant.id, QuarantineRecord) == 1

    assert TenantRecords.count(
             tenant.id,
             where(JournalEntry, [entry], not is_nil(entry.reverses_entry_id))
           ) > 0

    assert :ok = Company.destroy(tenant.id)
  end
end
