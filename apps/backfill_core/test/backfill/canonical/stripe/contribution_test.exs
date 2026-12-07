# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.ContributionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.Contribution

  defp base_payload do
    [
      source_id: "cont_123",
      amount: "100.00",
      currency: "USD",
      connection_id: "conn-1",
      description: "Climate donation"
    ]
  end

  describe "from_payload/1" do
    test "builds contribution from basic payload" do
      contrib = Contribution.from_payload(base_payload())

      assert contrib.source_id == "cont_123"
      assert Decimal.equal?(contrib.amount, Decimal.new("100.00"))
      assert contrib.currency == "USD"
      assert contrib.description == "Climate donation"
    end

    test "defaults program to climate" do
      contrib = Contribution.from_payload(base_payload())
      assert contrib.program == "climate"
    end

    test "defaults status to completed" do
      contrib = Contribution.from_payload(base_payload())
      assert contrib.status == "completed"
    end

    test "defaults source_system to stripe" do
      contrib = Contribution.from_payload(base_payload())
      assert contrib.source_system == "stripe"
    end

    test "uses contribution_id for source_id" do
      payload = [{:contribution_id, "custom_cont_id"} | base_payload()]
      contrib = Contribution.from_payload(payload)
      assert contrib.source_id == "custom_cont_id"
    end

    test "includes climate-specific fields" do
      payload =
        base_payload() ++
          [
            metric_tons: "2.5",
            delivery_year: 2026
          ]

      contrib = Contribution.from_payload(payload)
      assert Decimal.equal?(contrib.metric_tons, Decimal.new("2.5"))
      assert contrib.delivery_year == 2026
    end

    test "defaults metadata to empty maps" do
      contrib = Contribution.from_payload(base_payload())
      assert contrib.source_metadata == %{}
      assert contrib.metadata == %{}
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      contrib = Contribution.from_payload(base_payload())
      map = Contribution.to_map(contrib)

      assert is_map(map)
      assert map["source_id"] == "cont_123"
      assert map["program"] == "climate"
    end
  end
end
