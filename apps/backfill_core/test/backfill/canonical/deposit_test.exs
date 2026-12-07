# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.DepositTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Deposit

  defp base_payload do
    %{
      id: "dep-1",
      source_id: "src-dep-1",
      source_system: "stripe",
      connection_id: "conn-1",
      currency: "USD",
      total_amount: "1500.00",
      status: "completed",
      metadata: %{"batch" => "B1"}
    }
  end

  describe "from_payload/1" do
    test "builds deposit from basic payload" do
      deposit = Deposit.from_payload(base_payload())

      assert deposit.id == "dep-1"
      assert deposit.source_id == "src-dep-1"
      assert deposit.source_system == "stripe"
      assert deposit.connection_id == "conn-1"
      assert deposit.currency == "USD"
      assert Decimal.equal?(deposit.total_amount, Decimal.new("1500.00"))
      assert deposit.status == "completed"
      assert deposit.metadata == %{"batch" => "B1"}
    end

    test "defaults source_system to api" do
      payload = %{base_payload() | source_system: nil}
      deposit = Deposit.from_payload(payload)
      assert deposit.source_system == "api"
    end

    test "defaults status to pending" do
      payload = %{base_payload() | status: nil}
      deposit = Deposit.from_payload(payload)
      assert deposit.status == "pending"
    end

    test "defaults metadata to empty map" do
      payload = %{base_payload() | metadata: nil}
      deposit = Deposit.from_payload(payload)
      assert deposit.metadata == %{}
    end

    test "builds line items with indexes" do
      payload =
        Map.put(base_payload(), :line_items, [
          %{amount: "500.00", description: "Check 1"},
          %{amount: "1000.00", description: "Check 2"}
        ])

      deposit = Deposit.from_payload(payload)
      assert length(deposit.line_items) == 2

      [line1, line2] = deposit.line_items
      assert line1.line_number == 1
      assert Decimal.equal?(line1.amount, Decimal.new("500.00"))
      assert line1.description == "Check 1"
      assert line1.currency == "USD"

      assert line2.line_number == 2
      assert Decimal.equal?(line2.amount, Decimal.new("1000.00"))
    end

    test "handles empty line items" do
      deposit = Deposit.from_payload(base_payload())
      assert deposit.line_items == []
    end

    test "parses decimal amounts" do
      payload = %{base_payload() | total_amount: 42}
      deposit = Deposit.from_payload(payload)
      assert Decimal.equal?(deposit.total_amount, Decimal.new(42))
    end

    test "includes optional fields" do
      payload =
        base_payload()
        |> Map.put(:memo, "Deposit memo")
        |> Map.put(:deposit_to_account_id, "acct-1")
        |> Map.put(:deposit_to_account_code, "1000")
        |> Map.put(:cashback_amount, "25.00")
        |> Map.put(:cashback_account_id, "acct-2")

      deposit = Deposit.from_payload(payload)
      assert deposit.memo == "Deposit memo"
      assert deposit.deposit_to_account_id == "acct-1"
      assert deposit.deposit_to_account_code == "1000"
      assert Decimal.equal?(deposit.cashback_amount, Decimal.new("25.00"))
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      deposit = Deposit.from_payload(base_payload())
      map = Deposit.to_map(deposit)

      assert is_map(map)
      assert map["id"] == "dep-1"
      assert map["source_system"] == "stripe"
    end
  end
end
