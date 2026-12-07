# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.AdjustmentTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.Adjustment

  defp base_payload do
    [
      source_id: "adj_123",
      amount: "500.00",
      currency: "USD",
      connection_id: "conn-1",
      adjustment_type: "manual",
      description: "Balance adjustment"
    ]
  end

  describe "from_payload/1" do
    test "builds adjustment from basic payload" do
      adj = Adjustment.from_payload(base_payload())

      assert adj.source_id == "adj_123"
      assert Decimal.equal?(adj.amount, Decimal.new("500.00"))
      assert adj.currency == "USD"
      assert adj.connection_id == "conn-1"
      assert adj.adjustment_type == "manual"
      assert adj.description == "Balance adjustment"
    end

    test "defaults source_system to stripe" do
      adj = Adjustment.from_payload(base_payload())
      assert adj.source_system == "stripe"
    end

    test "defaults status to pending" do
      adj = Adjustment.from_payload(base_payload())
      assert adj.status == "pending"
    end

    test "uses adjustment_id for source_id" do
      payload = [{:adjustment_id, "custom_adj_id"} | base_payload()]
      adj = Adjustment.from_payload(payload)
      assert adj.source_id == "custom_adj_id"
    end

    test "defaults metadata to empty maps" do
      adj = Adjustment.from_payload(base_payload())
      assert adj.source_metadata == %{}
      assert adj.metadata == %{}
    end

    test "sets created_at to now when not provided" do
      adj = Adjustment.from_payload(base_payload())
      assert %DateTime{} = adj.created_at
    end

    test "includes multicurrency fields" do
      payload =
        base_payload() ++
          [
            source_currency: "EUR",
            settlement_currency: "USD",
            exchange_rate: "1.08"
          ]

      adj = Adjustment.from_payload(payload)
      assert adj.source_currency == "EUR"
      assert adj.settlement_currency == "USD"
      assert Decimal.equal?(adj.exchange_rate, Decimal.new("1.08"))
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      adj = Adjustment.from_payload(base_payload())
      map = Adjustment.to_map(adj)

      assert is_map(map)
      assert map["source_id"] == "adj_123"
      assert map["source_system"] == "stripe"
    end
  end
end
