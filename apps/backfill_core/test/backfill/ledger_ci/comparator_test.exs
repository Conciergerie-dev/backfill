# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.ComparatorTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.{Comparator, LedgerState}

  @document_id "10000000-0000-0000-0000-000000000001"
  @version_id "20000000-0000-0000-0000-000000000001"
  @policy_id "30000000-0000-0000-0000-000000000001"
  @cash_account_id "40000000-0000-0000-0000-000000000001"
  @expense_account_id "40000000-0000-0000-0000-000000000002"

  test "ignores generated metadata, account codes, and insertion order" do
    original = entry()

    reordered =
      original
      |> Map.put(:id, Ecto.UUID.generate())
      |> Map.put(:posted_at, ~U[2030-01-01 00:00:00Z])
      |> Map.update!(:lines, fn lines ->
        lines
        |> Enum.reverse()
        |> Enum.map(&Map.put(&1, :account_code, "renamed-display-code"))
      end)

    result = compare([original], [reordered])

    assert result.financial.equal?
    assert result.financial.lines_added == []
    assert result.financial.lines_removed == []
    assert result.financial.lines_changed == []
  end

  test "ignores generated entry and line fields when comparing results" do
    original = entry()

    mutations = [
      Map.put(original, :policy_run_id, Ecto.UUID.generate()),
      Map.put(original, :superseded_at, ~U[2030-01-01 00:00:00Z]),
      Map.put(original, :approval_set_id, Ecto.UUID.generate()),
      update_in(original, [:lines, Access.at(0)], &Map.put(&1, :id, Ecto.UUID.generate())),
      update_in(original, [:lines, Access.at(0)], &Map.put(&1, :line_number, 999))
    ]

    Enum.each(mutations, fn mutation ->
      result = compare([original], [mutation])
      assert result.financial.equal?
      assert result.outcomes.equal?
      assert result.financial.lines_added == []
      assert result.financial.lines_removed == []
      assert result.financial.lines_changed == []
    end)
  end

  test "pairs one unique stable source line as changed" do
    original = entry()

    changed =
      update_in(original, [:lines, Access.at(0), :functional_debit_amount], fn _amount ->
        Decimal.new("100.01")
      end)

    result = compare([original], [changed])

    refute result.financial.equal?
    assert result.financial.lines_added == []
    assert result.financial.lines_removed == []
    assert [change] = result.financial.lines_changed
    assert change["stable_key"]["source_line_id"] == "expense-line-1"
  end

  test "cancels exact duplicate line multisets by count" do
    duplicate = hd(entry().lines)
    base = %{entry() | lines: [duplicate, duplicate]}
    candidate = %{entry() | lines: [duplicate]}

    result = compare([base], [candidate])

    assert length(result.financial.lines_removed) == 1
    assert result.financial.lines_added == []
    assert result.financial.lines_changed == []
  end

  test "leaves ambiguous stable-key differences as additions and removals" do
    first = hd(entry().lines)
    second = Map.put(first, :functional_debit_amount, Decimal.new("101.00"))
    third = Map.put(first, :functional_debit_amount, Decimal.new("102.00"))
    fourth = Map.put(first, :functional_debit_amount, Decimal.new("103.00"))

    base = %{entry() | lines: [first, second]}
    candidate = %{entry() | lines: [third, fourth]}
    result = compare([base], [candidate])

    assert length(result.financial.lines_removed) == 2
    assert length(result.financial.lines_added) == 2
    assert result.financial.lines_changed == []
  end

  test "leaves a line without source identity as an addition and removal" do
    original = update_in(entry(), [:lines, Access.at(0)], &Map.put(&1, :source_line_id, nil))

    changed =
      update_in(original, [:lines, Access.at(0), :functional_debit_amount], fn _amount ->
        Decimal.new("100.01")
      end)

    result = compare([original], [changed])

    assert length(result.financial.lines_removed) == 1
    assert length(result.financial.lines_added) == 1
    assert result.financial.lines_changed == []
  end

  test "keeps financial and lifecycle outcome hashes separate" do
    posted = Map.put(entry(), :status, :posted)
    reversed = Map.put(entry(), :status, :reversed)

    result = compare([posted], [reversed])

    assert result.financial.equal?
    refute result.outcomes.equal?
  end

  test "reports roll-forwards, closed-period effects, coverage, and affected lineage" do
    original = entry()

    changed =
      update_in(original, [:lines, Access.at(0), :functional_debit_amount], fn _amount ->
        Decimal.new("100.01")
      end)

    base =
      LedgerState.new(%{
        financial_entries: [original],
        policy_outcomes: [policy_outcome(%{})],
        accounts: account_descriptors(),
        period_lock: %{books_closed_through: ~D[2026-07-31]}
      })

    candidate =
      LedgerState.new(%{
        financial_entries: [changed],
        policy_outcomes: [policy_outcome(%{outcome: :quarantined})],
        quarantines: [quarantine(%{})],
        accounts: account_descriptors(),
        period_lock: %{books_closed_through: ~D[2026-07-31]}
      })

    diff = Comparator.compare(base, candidate).financial

    assert [%{"account_id" => @expense_account_id, "delta" => "0.01"}] =
             diff.account_roll_forwards

    assert [%{"posting_period" => "2026-07", "delta" => "0.01"}] =
             Enum.map(diff.period_roll_forwards, &Map.take(&1, ["posting_period", "delta"]))

    assert Map.take(diff.quarantine_delta, ["base_count", "candidate_count", "delta"]) == %{
             "base_count" => 0,
             "candidate_count" => 1,
             "delta" => 1
           }

    assert length(diff.quarantine_delta["added"]) == 1
    assert diff.quarantine_delta["removed"] == []
    assert length(diff.posting_coverage_delta["lost"]) == 1
    assert length(diff.posting_coverage_delta["added"]) == 1

    assert [%{"document_id" => @document_id}] =
             Enum.map(diff.affected_documents, &Map.take(&1, ["document_id"]))

    assert [%{"account_id" => @expense_account_id}] =
             Enum.map(diff.closed_period_effects, &Map.take(&1, ["account_id"]))

    assert [%{"classification" => "operating_expense", "delta" => "0.01"}] =
             Enum.map(
               diff.statement_deltas["income_statement"],
               &Map.take(&1, ["classification", "delta"])
             )
  end

  test "outcome hashing is independent of entry insertion order" do
    first = Map.put(entry(), :status, :posted)

    second =
      entry()
      |> put_in([:lineage, :document_id], "10000000-0000-0000-0000-000000000002")
      |> put_in([:lineage, :document_version_id], "20000000-0000-0000-0000-000000000002")
      |> Map.put(:status, :reversed)

    result = compare([first, second], [second, first])

    assert result.financial.equal?
    assert result.outcomes.equal?
  end

  test "proposed semantic output participates only in the outcome plane" do
    original = LedgerState.new(proposed_entries: [Map.put(entry(), :status, :draft)])

    changed_entry =
      entry()
      |> put_in([:lines, Access.at(0), :debit_amount], Decimal.new("101.00"))
      |> Map.put(:status, :draft)

    changed = LedgerState.new(proposed_entries: [changed_entry])
    result = Comparator.compare(original, changed)

    assert result.financial.equal?
    refute result.outcomes.equal?
  end

  test "hashes stable policy and quarantine outcomes without generated metadata" do
    base =
      LedgerState.new(%{
        financial_entries: [entry()],
        policy_outcomes: [policy_outcome(%{id: Ecto.UUID.generate()})],
        quarantines: [quarantine(%{id: Ecto.UUID.generate()})],
        accounts: account_descriptors()
      })

    candidate =
      LedgerState.new(%{
        financial_entries: [entry()],
        policy_outcomes: [policy_outcome(%{id: Ecto.UUID.generate()})],
        quarantines: [quarantine(%{id: Ecto.UUID.generate()})],
        accounts: account_descriptors()
      })

    assert Comparator.compare(base, candidate).outcomes.equal?

    changed = %{candidate | quarantines: [quarantine(%{occurrence_count: 2})]}
    refute Comparator.compare(base, changed).outcomes.equal?
  end

  test "quarantine delta retains stable identity and detail when counts are unchanged" do
    base =
      LedgerState.new(
        quarantines: [
          quarantine(%{payload_hash: "old", details: %{"field" => "amount"}})
        ]
      )

    candidate =
      LedgerState.new(
        quarantines: [
          quarantine(%{payload_hash: "new", details: %{"field" => "currency"}})
        ]
      )

    delta = Comparator.compare(base, candidate).financial.quarantine_delta

    assert delta["delta"] == 0

    assert [%{"payload_hash" => "new", "details" => %{"field" => "currency"}}] =
             Enum.map(delta["added"], &Map.take(&1, ["payload_hash", "details"]))

    assert [%{"payload_hash" => "old", "details" => %{"field" => "amount"}}] =
             Enum.map(delta["removed"], &Map.take(&1, ["payload_hash", "details"]))
  end

  test "single-currency mode rejects mixed functional currencies" do
    eur =
      entry()
      |> Map.put(:functional_currency, "EUR")
      |> Map.update!(:lines, fn lines ->
        Enum.map(lines, &Map.put(&1, :functional_currency, "EUR"))
      end)

    assert_raise ArgumentError, ~r/multiple functional currencies/, fn ->
      Comparator.compare(
        LedgerState.new(financial_entries: [entry()], accounts: account_descriptors()),
        LedgerState.new(financial_entries: [eur], accounts: account_descriptors())
      )
    end
  end

  test "roll-forwards never fall back to transaction amounts across currencies" do
    foreign =
      entry()
      |> Map.put(:primary_transaction_currency, "EUR")
      |> Map.update!(:lines, fn lines ->
        Enum.map(lines, fn line ->
          line
          |> Map.put(:transaction_currency, "EUR")
          |> Map.put(:functional_debit_amount, nil)
          |> Map.put(:functional_credit_amount, nil)
        end)
      end)

    assert_raise ArgumentError, ~r/requires a functional amount/, fn ->
      compare([], [foreign])
    end
  end

  test "roll-forwards retain the amount fallback when both currency planes match" do
    same_currency =
      entry()
      |> Map.update!(:lines, fn lines ->
        Enum.map(lines, fn line ->
          line
          |> Map.put(:functional_debit_amount, nil)
          |> Map.put(:functional_credit_amount, nil)
        end)
      end)

    result = compare([], [same_currency])

    assert Enum.any?(result.financial.account_roll_forwards, fn roll_forward ->
             roll_forward["account_id"] == @expense_account_id and
               roll_forward["candidate_balance"] == "100"
           end)
  end

  test "closed-period comparison fails closed on malformed dates" do
    changed =
      entry()
      |> Map.put(:effective_date, "not-a-date")
      |> put_in([:lines, Access.at(0), :functional_debit_amount], Decimal.new("100.01"))

    base =
      LedgerState.new(
        financial_entries: [entry()],
        accounts: account_descriptors(),
        period_lock: %{books_closed_through: ~D[2026-07-31]}
      )

    candidate =
      LedgerState.new(
        financial_entries: [changed],
        accounts: account_descriptors(),
        period_lock: %{books_closed_through: ~D[2026-07-31]}
      )

    assert_raise ArgumentError, ~r/malformed effective date/, fn ->
      Comparator.compare(base, candidate)
    end

    malformed_lock = %{candidate | period_lock: %{books_closed_through: "not-a-date"}}

    assert_raise ArgumentError, ~r/malformed period-lock date/, fn ->
      Comparator.compare(base, malformed_lock)
    end
  end

  test "statement deltas fail closed when a referenced account descriptor is missing" do
    incomplete_accounts = %{@expense_account_id => %{type: :expense}}

    assert_raise ArgumentError, ~r/missing account descriptor/, fn ->
      Comparator.compare(
        LedgerState.new(financial_entries: [entry()], accounts: incomplete_accounts),
        LedgerState.new(financial_entries: [entry()], accounts: incomplete_accounts)
      )
    end
  end

  test "cash-flow deltas use production account classification and indirect net income" do
    changed =
      entry()
      |> put_in(
        [:lines, Access.at(0), :functional_debit_amount],
        Decimal.new("100.01")
      )
      |> put_in(
        [:lines, Access.at(1), :functional_credit_amount],
        Decimal.new("100.01")
      )

    accounts = %{
      @expense_account_id => %{
        id: @expense_account_id,
        account_id: @expense_account_id,
        name: "Operating expense",
        type: "expense",
        sub_type: "expense",
        slot: "expense"
      },
      @cash_account_id => %{
        id: @cash_account_id,
        account_id: @cash_account_id,
        name: "Cash",
        type: "asset",
        sub_type: "bank",
        slot: "cash"
      }
    }

    base = LedgerState.new(financial_entries: [entry()], accounts: accounts)
    candidate = LedgerState.new(financial_entries: [changed], accounts: accounts)

    assert [%{"classification" => "operating", "delta" => "-0.01"}] =
             candidate
             |> then(&Comparator.compare(base, &1))
             |> get_in([:financial, :statement_deltas, "cash_flow"])
             |> Enum.map(&Map.take(&1, ["classification", "delta"]))
  end

  defp compare(base_entries, candidate_entries) do
    Comparator.compare(
      LedgerState.new(financial_entries: base_entries, accounts: account_descriptors()),
      LedgerState.new(financial_entries: candidate_entries, accounts: account_descriptors())
    )
  end

  defp account_descriptors do
    %{
      @expense_account_id => %{type: :expense, sub_type: "operating_expense"},
      @cash_account_id => %{
        type: :asset,
        sub_type: "cash",
        cash_flow_classification: "operating"
      }
    }
  end

  defp policy_outcome(overrides) do
    Map.merge(
      %{
        document_id: @document_id,
        document_version_id: @version_id,
        policy_id: @policy_id,
        outcome: :posted,
        posting_mode: :auto_post
      },
      overrides
    )
  end

  defp quarantine(overrides) do
    Map.merge(
      %{
        workflow: "invoice",
        reason: "validation_error",
        payload_hash: "payload-hash",
        status: :open,
        occurrence_count: 1
      },
      overrides
    )
  end

  defp entry do
    %{
      lineage: %{
        document_id: @document_id,
        document_version_id: @version_id,
        policy_id: @policy_id
      },
      effective_date: ~D[2026-07-18],
      posting_period: "2026-07",
      functional_currency: "USD",
      primary_transaction_currency: "USD",
      currency_conversion_status: :not_required,
      lines: [
        %{
          account_id: @expense_account_id,
          account_code: "5000",
          debit_amount: Decimal.new("100.00"),
          credit_amount: nil,
          transaction_currency: "USD",
          transaction_debit_amount: Decimal.new("100.00"),
          transaction_credit_amount: nil,
          functional_currency: "USD",
          functional_debit_amount: Decimal.new("100.00"),
          functional_credit_amount: nil,
          source_version_id: @version_id,
          source_line_id: "expense-line-1",
          dimensions: %{"department" => "engineering"}
        },
        %{
          account_id: @cash_account_id,
          account_code: nil,
          debit_amount: nil,
          credit_amount: Decimal.new("100.00"),
          transaction_currency: "USD",
          transaction_debit_amount: nil,
          transaction_credit_amount: Decimal.new("100.00"),
          functional_currency: "USD",
          functional_debit_amount: nil,
          functional_credit_amount: Decimal.new("100.00"),
          source_version_id: @version_id,
          source_line_id: "cash-line-1",
          dimensions: %{}
        }
      ]
    }
  end
end
