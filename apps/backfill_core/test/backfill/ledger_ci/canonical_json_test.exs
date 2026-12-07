# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.CanonicalJSONTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.CanonicalJSON

  test "sorts object keys recursively without reordering arrays" do
    left = %{
      "z" => [%{"b" => 2, "a" => 1}, %{"d" => 4, "c" => 3}],
      "a" => %{"second" => true, "first" => false}
    }

    right = %{
      "a" => %{"first" => false, "second" => true},
      "z" => [%{"a" => 1, "b" => 2}, %{"c" => 3, "d" => 4}]
    }

    assert CanonicalJSON.encode!(left) == CanonicalJSON.encode!(right)

    refute CanonicalJSON.encode!(left) ==
             CanonicalJSON.encode!(Map.put(right, "z", Enum.reverse(right["z"])))
  end

  test "normalizes equivalent decimals and signed zero" do
    assert CanonicalJSON.encode!(%{amount: Decimal.new("100.000")}) ==
             CanonicalJSON.encode!(%{"amount" => Decimal.new("1E+2")})

    assert CanonicalJSON.encode!(Decimal.new("-0.000")) == CanonicalJSON.encode!(Decimal.new(0))
  end

  test "normalizes atoms and temporal values" do
    first = %{
      status: :passed,
      date: ~D[2026-07-17],
      timestamp: ~U[2026-07-17 12:00:00Z]
    }

    second = %{
      "timestamp" => ~U[2026-07-17 12:00:00.000000Z],
      "date" => "2026-07-17",
      "status" => "passed"
    }

    assert CanonicalJSON.encode!(first) == CanonicalJSON.encode!(second)
  end

  test "rejects object keys that collide after atom normalization" do
    assert_raise ArgumentError, ~r/duplicate key/, fn ->
      CanonicalJSON.encode!(%{:status => :passed, "status" => "failed"})
    end
  end

  test "rejects unloaded Ash fields instead of hashing loader state" do
    unloaded = %Ash.NotLoaded{field: :lines, type: :relationship}

    assert_raise ArgumentError, ~r/cannot encode unloaded Ash field :lines/, fn ->
      CanonicalJSON.encode!(%{lines: unloaded})
    end
  end

  test "rejects unloaded Ecto associations instead of hashing loader state" do
    unloaded = %Ecto.Association.NotLoaded{
      __field__: :lines,
      __owner__: __MODULE__,
      __cardinality__: :many
    }

    assert_raise ArgumentError, ~r/cannot encode unloaded Ecto association :lines/, fn ->
      CanonicalJSON.encode!(%{lines: unloaded})
    end
  end

  test "sha256 returns a stable lowercase digest" do
    assert CanonicalJSON.sha256(%{b: 2, a: 1}) ==
             "43258cff783fe7036d8a43033f830adfc60ec037382473548ac742b888292777"
  end
end
