# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.TopupTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.Topup

  defp base_payload do
    [
      source_id: "tu_123",
      amount: "5000.00",
      currency: "USD",
      connection_id: "conn-1",
      source_type: "ach_credit_transfer",
      description: "ACH topup"
    ]
  end

  describe "from_payload/1" do
    test "builds topup from basic payload" do
      topup = Topup.from_payload(base_payload())

      assert topup.source_id == "tu_123"
      assert Decimal.equal?(topup.amount, Decimal.new("5000.00"))
      assert topup.currency == "USD"
      assert topup.source_type == "ach_credit_transfer"
      assert topup.description == "ACH topup"
    end

    test "defaults source_system to stripe" do
      topup = Topup.from_payload(base_payload())
      assert topup.source_system == "stripe"
    end

    test "defaults status to pending" do
      topup = Topup.from_payload(base_payload())
      assert topup.status == "pending"
    end

    test "uses topup_id for source_id" do
      payload = [{:topup_id, "custom_topup_id"} | base_payload()]
      topup = Topup.from_payload(payload)
      assert topup.source_id == "custom_topup_id"
    end

    test "defaults metadata to empty maps" do
      topup = Topup.from_payload(base_payload())
      assert topup.source_metadata == %{}
      assert topup.metadata == %{}
    end

    test "includes failure fields" do
      payload =
        base_payload() ++
          [
            failure_code: "insufficient_funds",
            failure_message: "Bank returned NSF"
          ]

      topup = Topup.from_payload(payload)
      assert topup.failure_code == "insufficient_funds"
      assert topup.failure_message == "Bank returned NSF"
    end

    test "includes expected_availability_date" do
      date = ~D[2025-03-15]
      payload = base_payload() ++ [expected_availability_date: date]
      topup = Topup.from_payload(payload)
      assert topup.expected_availability_date == date
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      topup = Topup.from_payload(base_payload())
      map = Topup.to_map(topup)

      assert is_map(map)
      assert map["source_id"] == "tu_123"
      assert map["source_type"] == "ach_credit_transfer"
    end
  end
end
