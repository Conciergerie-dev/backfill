# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.InvariantsTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.Invariants

  @hash_a String.duplicate("a", 64)
  @hash_b String.duplicate("b", 64)

  test "the complete code-owned blocking suite passes for balanced, covered output" do
    results = Invariants.evaluate(valid_input() |> Map.put(:blocking, false))

    assert Enum.map(results, & &1.name) == [
             :functional_currency_balance,
             :transaction_currency_balance,
             :accounting_equation,
             :lifecycle_lineage,
             :policy_coverage,
             :closed_periods,
             :quarantine,
             :determinism
           ]

    assert Enum.all?(results, &(&1.status == :passed))
    assert Enum.all?(results, & &1.blocking)
  end

  test "functional and transaction-currency balance are evaluated independently" do
    functional_unbalanced =
      update_in(valid_input(), [:entries, Access.at(0), :lines, Access.at(1)], fn line ->
        %{line | functional_credit_amount: "99.99"}
      end)

    assert invariant(functional_unbalanced, :functional_currency_balance).status == :failed
    assert invariant(functional_unbalanced, :transaction_currency_balance).status == :passed

    transaction_unbalanced =
      update_in(valid_input(), [:entries, Access.at(0), :lines, Access.at(1)], fn line ->
        %{line | transaction_credit_amount: "89.99"}
      end)

    assert invariant(transaction_unbalanced, :functional_currency_balance).status == :passed
    assert invariant(transaction_unbalanced, :transaction_currency_balance).status == :failed
  end

  test "accounting equation is blocking and fails closed without valid control points" do
    unbalanced =
      put_in(
        valid_input(),
        [:accounting_equation_control_points, Access.at(0), :assets],
        "100.01"
      )

    result = invariant(unbalanced, :accounting_equation)
    assert result.status == :failed
    assert result.blocking

    assert [%{code: :accounting_equation_unbalanced, difference: "0.01"}] =
             result.details.issues

    missing = Map.put(valid_input(), :accounting_equation_control_points, [])

    assert [%{code: :missing_accounting_equation_control_points}] =
             invariant(missing, :accounting_equation).details.issues
  end

  test "missing valuation amounts fail closed instead of falling back to legacy amounts" do
    input =
      put_in(
        valid_input(),
        [:entries, Access.at(0), :lines, Access.at(0), :functional_debit_amount],
        nil
      )

    result = invariant(input, :functional_currency_balance)

    assert result.status == :failed
    assert [%{code: :invalid_currency_amounts}] = result.details.issues
  end

  test "orphan entries, inconsistent lineage, incomplete runs, and duplicate active runs fail" do
    duplicate =
      policy_run(%{
        id: "run-2",
        journal_entry_id: nil,
        canonical_document_version_id: "version-2",
        status: :running
      })

    input =
      valid_input()
      |> put_in([:entries, Access.at(0), :canonical_document_id], "wrong-document")
      |> Map.update!(:policy_runs, &[duplicate | &1])

    result = invariant(input, :lifecycle_lineage)
    codes = Enum.map(result.details.issues, & &1.code)

    assert result.status == :failed
    assert :lineage_mismatch in codes
    assert :incomplete_policy_run in codes
    assert :duplicate_active_policy_runs in codes
  end

  test "pending reversal is valid before the approved reversal id is recorded" do
    draft_reversal =
      journal_entry()
      |> Map.put(:id, "entry-reversal")
      |> Map.put(:status, :draft)
      |> Map.put(:reverses_entry_id, "entry-1")

    input =
      valid_input()
      |> put_in([:entries, Access.at(0), :status], :pending_reversal)
      |> put_in([:policy_runs, Access.at(0), :status], :pending_reversal)
      |> Map.update!(:entries, &[draft_reversal | &1])

    assert invariant(input, :lifecycle_lineage).status == :passed
  end

  test "a terminal historical run may share the certified version identity" do
    duplicate = policy_run(%{id: "run-2", status: :superseded, journal_entry_id: nil})
    duplicated = Map.update!(valid_input(), :policy_runs, &[duplicate | &1])

    assert invariant(duplicated, :lifecycle_lineage).status == :passed
  end

  test "explicit manual lineage is accepted while unclassified legacy lineage fails closed" do
    manual =
      Map.merge(journal_entry(), %{
        id: "manual-entry",
        policy_id: nil,
        lineage_kind: :manual_workflow,
        lineage_key: "api:manual-entry"
      })

    accepted = Map.update!(valid_input(), :entries, &[manual | &1])
    assert invariant(accepted, :lifecycle_lineage).status == :passed

    legacy = %{manual | lineage_kind: :legacy_unclassified, lineage_key: nil}
    rejected = Map.update!(valid_input(), :entries, &[legacy | &1])
    result = invariant(rejected, :lifecycle_lineage)

    assert result.status == :failed
    assert Enum.any?(result.details.issues, &(&1.code == :legacy_unclassified_lineage))
  end

  test "lost policy coverage is blocking" do
    input = Map.put(valid_input(), :candidate_policy_coverage, [])
    result = invariant(input, :policy_coverage)

    assert result.status == :failed
    assert result.blocking
    assert [%{code: :lost_policy_coverage, lost: [lost]}] = result.details.issues
    assert lost.document_id == "document-1"
    assert lost.policy_id == "policy-1"
  end

  test "nil policy coverage identity fails closed without raising" do
    invalid =
      put_in(valid_input(), [:candidate_policy_coverage, Access.at(0), :document_version_id], nil)

    result = invariant(invalid, :policy_coverage)

    assert result.status == :failed

    assert Enum.any?(
             result.details.issues,
             &(&1.code == :invalid_policy_coverage_identity and &1.side == :candidate)
           )
  end

  test "any closed-period effect is blocking" do
    input = Map.put(valid_input(), :closed_period_effects, [%{period: "2025-12", amount: "1.00"}])
    result = invariant(input, :closed_periods)

    assert result.status == :failed
    assert [%{code: :closed_period_effects}] = result.details.issues
  end

  test "new quarantine is detected even when the total count does not increase" do
    input =
      valid_input()
      |> Map.put(:base_quarantine, %{items: [%{document_id: "old"}], count: 1})
      |> Map.put(:candidate_quarantine, %{items: [%{document_id: "new"}], count: 1})

    result = invariant(input, :quarantine)

    assert result.status == :failed

    assert [%{code: :quarantine_increased, base_count: 1, candidate_count: 1, new_items: [item]}] =
             result.details.issues

    assert item.document_id == "new"
  end

  test "increased quarantine counts and nondeterministic replay hashes fail" do
    input =
      valid_input()
      |> Map.put(:base_quarantine, 2)
      |> Map.put(:candidate_quarantine, 3)
      |> Map.put(:second_semantic_hash, @hash_b)

    assert invariant(input, :quarantine).status == :failed

    determinism = invariant(input, :determinism)
    assert determinism.status == :failed
    assert [%{code: :determinism_mismatch}] = determinism.details.issues
  end

  test "results are independent of input ordering" do
    input = valid_input()

    reversed = %{
      input
      | entries: Enum.reverse(input.entries),
        policy_runs: Enum.reverse(input.policy_runs)
    }

    assert Invariants.evaluate(input) == Invariants.evaluate(reversed)
  end

  defp invariant(input, name) do
    input
    |> Invariants.evaluate()
    |> Enum.find(&(&1.name == name))
  end

  defp valid_input do
    %{
      entries: [journal_entry()],
      policy_runs: [policy_run()],
      accounting_equation_control_points: [
        %{
          name: "candidate-close",
          currency: "USD",
          assets: "100.00",
          liabilities: "20.00",
          equity: "80.00"
        }
      ],
      expected_policy_coverage: [coverage()],
      candidate_policy_coverage: [coverage()],
      closed_period_effects: [],
      base_quarantine: [],
      candidate_quarantine: [],
      first_semantic_hash: @hash_a,
      second_semantic_hash: @hash_a
    }
  end

  defp journal_entry do
    %{
      id: "entry-1",
      tenant_id: "tenant-1",
      policy_id: "run-1",
      canonical_document_id: "document-1",
      canonical_document_version_id: "version-1",
      status: :posted,
      functional_currency: "USD",
      primary_transaction_currency: "EUR",
      lines: [
        %{
          account_id: "account-1",
          functional_debit_amount: "100.00",
          functional_credit_amount: nil,
          transaction_debit_amount: "90.00",
          transaction_credit_amount: nil
        },
        %{
          account_id: "account-2",
          functional_debit_amount: nil,
          functional_credit_amount: "100.00",
          transaction_debit_amount: nil,
          transaction_credit_amount: "90.00"
        }
      ]
    }
  end

  defp policy_run(overrides \\ %{}) do
    Map.merge(
      %{
        id: "run-1",
        tenant_id: "tenant-1",
        policy_id: "policy-1",
        canonical_document_id: "document-1",
        canonical_document_version_id: "version-1",
        status: :completed,
        journal_entry_id: "entry-1",
        reversal_entry_id: nil
      },
      overrides
    )
  end

  defp coverage do
    %{
      tenant_id: "tenant-1",
      document_id: "document-1",
      document_version_id: "version-1",
      policy_id: "policy-1"
    }
  end
end
