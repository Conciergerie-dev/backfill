# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Currency.SafetyTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Backfill.Currency.Safety

  test "detects fixed-scale patterns in Elixir and JavaScript production diffs" do
    diff = """
    diff --git a/apps/backfill_core/lib/backfill/example.ex b/apps/backfill_core/lib/backfill/example.ex
    +++ b/apps/backfill_core/lib/backfill/example.ex
    +amount |> Decimal.round(2)
    +Decimal.mult(amount, 100)
    +amount |> Decimal.mult(100)
    diff --git a/apps/backfill_app/assets/js/example.js b/apps/backfill_app/assets/js/example.js
    +++ b/apps/backfill_app/assets/js/example.js
    +amount.toFixed(2)
    """

    violations = Safety.added_production_violations(diff)

    assert Enum.count(violations, fn {_, _, reason} ->
             reason == "fixed two-decimal Decimal.round"
           end) == 1

    assert Enum.count(violations, fn {_, _, reason} ->
             reason == "fixed Decimal.mult by 100 money conversion"
           end) == 2

    assert Enum.count(violations, fn {file, _, reason} ->
             file == "apps/backfill_app/assets/js/example.js" and
               reason == "fixed two-decimal JavaScript toFixed"
           end) == 1
  end

  test "ignores tests, fixtures, and currency boundary implementations" do
    diff = """
    +++ b/apps/backfill_core/test/backfill/example_test.exs
    +amount |> Decimal.round(2)
    +++ b/apps/backfill_core/priv/connectors/example/fixtures/sample.js
    +amount.toFixed(2)
    +++ b/apps/backfill_core/lib/backfill/money/currency.ex
    +Decimal.mult(amount, 100)
    """

    assert Safety.added_production_violations(diff) == []
  end
end
