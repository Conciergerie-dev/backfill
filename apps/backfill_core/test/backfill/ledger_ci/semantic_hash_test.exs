# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.SemanticHashTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Backfill.LedgerCI.SemanticHash

  @document_id "10000000-0000-0000-0000-000000000001"
  @version_id "20000000-0000-0000-0000-000000000001"
  @policy_id "30000000-0000-0000-0000-000000000001"
  @cash_account_id "40000000-0000-0000-0000-000000000001"
  @expense_account_id "40000000-0000-0000-0000-000000000002"

  describe "ignored generated metadata" do
    test "ignores generated journal-entry, policy-run, and line UUIDs" do
      original = base_entry()

      changed =
        original
        |> Map.put(:id, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        |> Map.put(:policy_run_id, "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
        |> Map.update!(:lines, fn lines ->
          Enum.map(lines, &Map.put(&1, :id, Ecto.UUID.generate()))
        end)

      assert SemanticHash.hash([original]) == SemanticHash.hash([changed])
    end

    test "ignores posted_at" do
      original = base_entry()
      changed = Map.put(original, :posted_at, ~U[2030-01-01 00:00:00Z])

      assert SemanticHash.hash([original]) == SemanticHash.hash([changed])
    end

    test "ignores superseded_at" do
      original = base_entry()
      changed = Map.put(original, :superseded_at, ~U[2030-01-01 00:00:00Z])

      assert SemanticHash.hash([original]) == SemanticHash.hash([changed])
    end

    test "ignores approval_set_id" do
      original = base_entry()

      changed =
        Map.put(original, :approval_set_id, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")

      assert SemanticHash.hash([original]) == SemanticHash.hash([changed])
    end

    test "ignores account_code and uses account_id exclusively" do
      original = base_entry()

      changed_code =
        Map.update!(original, :lines, fn [first | rest] ->
          [Map.put(first, :account_code, "renamed-display-code") | rest]
        end)

      changed_account =
        Map.update!(original, :lines, fn [first | rest] ->
          [Map.put(first, :account_id, "40000000-0000-0000-0000-000000000099") | rest]
        end)

      assert SemanticHash.hash([original]) == SemanticHash.hash([changed_code])
      refute SemanticHash.hash([original]) == SemanticHash.hash([changed_account])
    end
  end

  property "is independent of entry and line insertion order" do
    entries = [base_entry(), second_entry(), third_entry()]
    expected = SemanticHash.hash(entries)

    check all(
            entry_order <- StreamData.member_of(permutations(entries)),
            line_order <- StreamData.member_of(permutations(base_entry().lines))
          ) do
      [first | rest] = entry_order
      reordered = [Map.put(first, :lines, line_order) | rest]

      assert SemanticHash.hash(reordered) == expected
    end
  end

  test "normalizes equivalent decimal representations and nested JSON key order" do
    original = base_entry()

    equivalent =
      original
      |> put_in([:lines, Access.at(0), :debit_amount], Decimal.new("100.0000"))
      |> put_in([:lines, Access.at(0), :dimensions], %{"region" => "west", "team" => "ops"})

    normalized =
      original
      |> put_in([:lines, Access.at(0), :debit_amount], Decimal.new("1E+2"))
      |> put_in([:lines, Access.at(0), :dimensions], %{"team" => "ops", "region" => "west"})

    assert SemanticHash.hash([equivalent]) == SemanticHash.hash([normalized])
  end

  test "normalizes currency codes case-insensitively" do
    original = base_entry()

    lowercase =
      original
      |> Map.put(:functional_currency, "usd")
      |> Map.put(:primary_transaction_currency, "eur")
      |> Map.update!(:lines, fn lines ->
        Enum.map(lines, fn line ->
          %{line | transaction_currency: "eur", functional_currency: "usd"}
        end)
      end)

    assert SemanticHash.hash([original]) == SemanticHash.hash([lowercase])
  end

  describe "semantic mutation detection" do
    test "detects a one-cent amount change" do
      assert_mutation_detected([:lines, Access.at(0), :debit_amount], Decimal.new("100.01"))
    end

    test "detects an account swap" do
      assert_mutation_detected(
        [:lines, Access.at(0), :account_id],
        "40000000-0000-0000-0000-000000000099"
      )
    end

    test "detects an effective-date shift" do
      assert_mutation_detected([:effective_date], ~D[2026-07-18])
    end

    test "detects a dimension change" do
      assert_mutation_detected(
        [:lines, Access.at(0), :dimensions],
        %{"department" => "engineering"}
      )
    end

    test "detects an entity change" do
      assert_mutation_detected(
        [:entity_id],
        "a0000000-0000-0000-0000-000000000001"
      )
    end

    test "detects a posting-period change" do
      assert_mutation_detected([:posting_period], "2026-08")
    end

    test "detects journal currency and rate provenance changes" do
      assert_mutation_detected([:functional_currency], "EUR")
      assert_mutation_detected([:primary_transaction_currency], "GBP")
      assert_mutation_detected([:rate_date], ~D[2026-07-16])
      assert_mutation_detected([:rate_provenance], %{"provider" => "replacement"})
      assert_mutation_detected([:currency_conversion_status], :missing_rate)
    end

    test "detects transaction and functional amount changes" do
      assert_mutation_detected(
        [:lines, Access.at(0), :transaction_debit_amount],
        Decimal.new("81.01")
      )

      assert_mutation_detected(
        [:lines, Access.at(0), :functional_debit_amount],
        Decimal.new("100.01")
      )
    end

    test "detects line currency, FX, valuation, and source-lineage changes" do
      assert_mutation_detected([:lines, Access.at(0), :transaction_currency], "GBP")
      assert_mutation_detected([:lines, Access.at(0), :functional_currency], "EUR")
      assert_mutation_detected([:lines, Access.at(0), :exchange_rate], Decimal.new("1.24"))
      assert_mutation_detected([:lines, Access.at(0), :exchange_rate_date], ~D[2026-07-16])
      assert_mutation_detected([:lines, Access.at(0), :exchange_rate_source], "manual")

      assert_mutation_detected(
        [:lines, Access.at(0), :exchange_rate_metadata],
        %{"quote_convention" => "functional_per_transaction", "provider" => "replacement"}
      )

      assert_mutation_detected([:lines, Access.at(0), :valuation_basis], :historical)
      assert_mutation_detected([:lines, Access.at(0), :source_line_id], "expense-line-2")
    end

    test "detects a lineage break" do
      assert_mutation_detected(
        [:lineage, :document_version_id],
        "20000000-0000-0000-0000-000000000099"
      )
    end

    test "detects reversal and replacement linkage changes" do
      reversal = Map.put(base_entry(), :reversal_of, second_entry().lineage)
      replacement = Map.put(base_entry(), :replaced_by, second_entry().lineage)

      refute SemanticHash.hash([base_entry()]) == SemanticHash.hash([reversal])
      refute SemanticHash.hash([base_entry()]) == SemanticHash.hash([replacement])
    end
  end

  test "from_journal_entry resolves the accounting policy through PolicyRun" do
    policy_run_id = "50000000-0000-0000-0000-000000000001"

    journal_entry = %{
      id: "60000000-0000-0000-0000-000000000001",
      policy_id: policy_run_id,
      effective_date: ~D[2026-07-17],
      posting_period: "2026-07",
      functional_currency: "USD",
      primary_transaction_currency: "EUR",
      rate_date: ~D[2026-07-17],
      rate_provenance: %{"provider" => "ecb"},
      currency_conversion_status: :complete,
      lines: base_entry().lines
    }

    policy_run = %{
      id: policy_run_id,
      policy_id: @policy_id,
      canonical_document_id: @document_id,
      canonical_document_version_id: @version_id
    }

    semantic_entry = SemanticHash.from_journal_entry(journal_entry, policy_run)

    assert semantic_entry.lineage.policy_id == @policy_id
    refute semantic_entry.lineage.policy_id == policy_run_id
    assert semantic_entry.functional_currency == "USD"
    assert semantic_entry.primary_transaction_currency == "EUR"
    assert semantic_entry.rate_date == ~D[2026-07-17]
    assert semantic_entry.rate_provenance == %{"provider" => "ecb"}
    assert semantic_entry.currency_conversion_status == :complete
  end

  test "from_journal_entry refuses to hash generated reversal linkage" do
    journal_entry = %{
      policy_id: "50000000-0000-0000-0000-000000000001",
      reverses_entry_id: "60000000-0000-0000-0000-000000000001",
      effective_date: ~D[2026-07-17],
      posting_period: "2026-07",
      lines: base_entry().lines
    }

    policy_run = %{
      id: "50000000-0000-0000-0000-000000000001",
      policy_id: @policy_id,
      canonical_document_id: @document_id,
      canonical_document_version_id: @version_id
    }

    assert_raise ArgumentError, ~r/reversal entries require :reversal_of stable lineage/, fn ->
      SemanticHash.from_journal_entry(journal_entry, policy_run)
    end
  end

  defp assert_mutation_detected(path, value) do
    original = base_entry()
    changed = put_in(original, path, value)

    refute SemanticHash.hash([original]) == SemanticHash.hash([changed])
  end

  defp base_entry do
    %{
      id: "60000000-0000-0000-0000-000000000001",
      policy_run_id: "50000000-0000-0000-0000-000000000001",
      posted_at: ~U[2026-07-17 12:00:00Z],
      superseded_at: nil,
      approval_set_id: nil,
      lineage: %{
        document_id: @document_id,
        document_version_id: @version_id,
        policy_id: @policy_id
      },
      effective_date: ~D[2026-07-17],
      posting_period: "2026-07",
      functional_currency: "USD",
      primary_transaction_currency: "EUR",
      rate_date: ~D[2026-07-17],
      rate_provenance: %{"provider" => "ecb"},
      currency_conversion_status: :complete,
      dimensions: %{"department" => "operations"},
      lines: [
        %{
          id: "70000000-0000-0000-0000-000000000001",
          line_number: 1,
          account_id: @expense_account_id,
          account_code: "5000",
          debit_amount: Decimal.new("100.00"),
          credit_amount: nil,
          transaction_currency: "EUR",
          transaction_debit_amount: Decimal.new("81.00"),
          transaction_credit_amount: nil,
          functional_currency: "USD",
          functional_debit_amount: Decimal.new("100.00"),
          functional_credit_amount: nil,
          exchange_rate: Decimal.new("1.234567"),
          exchange_rate_date: ~D[2026-07-17],
          exchange_rate_source: "ecb",
          exchange_rate_metadata: %{
            "provider" => "ecb",
            "quote_convention" => "functional_per_transaction"
          },
          valuation_basis: :current,
          source_version_id: @version_id,
          source_line_id: "expense-line-1",
          class_id: "80000000-0000-0000-0000-000000000001",
          dimensions: %{"team" => "ops", "region" => "west"}
        },
        %{
          id: "70000000-0000-0000-0000-000000000002",
          line_number: 2,
          account_id: @cash_account_id,
          account_code: nil,
          debit_amount: nil,
          credit_amount: Decimal.new("100.00"),
          transaction_currency: "EUR",
          transaction_debit_amount: nil,
          transaction_credit_amount: Decimal.new("81.00"),
          functional_currency: "USD",
          functional_debit_amount: nil,
          functional_credit_amount: Decimal.new("100.00"),
          exchange_rate: Decimal.new("1.234567"),
          exchange_rate_date: ~D[2026-07-17],
          exchange_rate_source: "ecb",
          exchange_rate_metadata: %{
            "provider" => "ecb",
            "quote_convention" => "functional_per_transaction"
          },
          valuation_basis: :current,
          source_version_id: @version_id,
          source_line_id: "cash-line-1",
          location_id: "90000000-0000-0000-0000-000000000001",
          dimensions: %{}
        }
      ]
    }
  end

  defp second_entry do
    base_entry()
    |> put_in([:lineage, :document_id], "10000000-0000-0000-0000-000000000002")
    |> put_in([:lineage, :document_version_id], "20000000-0000-0000-0000-000000000002")
  end

  defp third_entry do
    base_entry()
    |> put_in([:lineage, :document_id], "10000000-0000-0000-0000-000000000003")
    |> put_in([:lineage, :document_version_id], "20000000-0000-0000-0000-000000000003")
  end

  defp permutations([]), do: [[]]

  defp permutations(values) do
    for value <- values,
        rest <- permutations(List.delete(values, value)) do
      [value | rest]
    end
  end
end
