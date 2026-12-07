# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.ReserveTransactionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.ReserveTransaction

  defp base_payload do
    [
      source_id: "rt_123",
      amount: "-1000.00",
      currency: "USD",
      connection_id: "conn-1",
      reserve_type: "hold",
      description: "Funds held in reserve"
    ]
  end

  describe "from_payload/1" do
    test "builds reserve transaction from basic payload" do
      rt = ReserveTransaction.from_payload(base_payload())

      assert rt.source_id == "rt_123"
      assert Decimal.equal?(rt.amount, Decimal.new("-1000.00"))
      assert rt.currency == "USD"
      assert rt.reserve_type == "hold"
      assert rt.description == "Funds held in reserve"
    end

    test "defaults status to completed" do
      rt = ReserveTransaction.from_payload(base_payload())
      assert rt.status == "completed"
    end

    test "defaults source_system to stripe" do
      rt = ReserveTransaction.from_payload(base_payload())
      assert rt.source_system == "stripe"
    end

    test "uses reserve_transaction_id for source_id" do
      payload = [{:reserve_transaction_id, "custom_rt_id"} | base_payload()]
      rt = ReserveTransaction.from_payload(payload)
      assert rt.source_id == "custom_rt_id"
    end

    test "includes reason field" do
      payload = base_payload() ++ [reason: "dispute_hold"]
      rt = ReserveTransaction.from_payload(payload)
      assert rt.reason == "dispute_hold"
    end

    test "defaults metadata to empty maps" do
      rt = ReserveTransaction.from_payload(base_payload())
      assert rt.source_metadata == %{}
      assert rt.metadata == %{}
    end

    test "includes multicurrency fields" do
      payload =
        base_payload() ++
          [
            source_currency: "GBP",
            settlement_currency: "USD",
            exchange_rate: "1.27"
          ]

      rt = ReserveTransaction.from_payload(payload)
      assert rt.source_currency == "GBP"
      assert rt.settlement_currency == "USD"
      assert Decimal.equal?(rt.exchange_rate, Decimal.new("1.27"))
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      rt = ReserveTransaction.from_payload(base_payload())
      map = ReserveTransaction.to_map(rt)

      assert is_map(map)
      assert map["source_id"] == "rt_123"
      assert map["reserve_type"] == "hold"
    end
  end
end
