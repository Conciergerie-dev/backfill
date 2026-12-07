# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.FeeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.Fee

  defp base_payload do
    [
      source_id: "fee_123",
      amount: "29.99",
      currency: "USD",
      connection_id: "conn-1",
      fee_type: "billing",
      description: "Stripe subscription fee"
    ]
  end

  describe "from_payload/1" do
    test "builds fee from basic payload" do
      fee = Fee.from_payload(base_payload())

      assert fee.source_id == "fee_123"
      assert Decimal.equal?(fee.amount, Decimal.new("29.99"))
      assert fee.currency == "USD"
      assert fee.fee_type == "billing"
      assert fee.description == "Stripe subscription fee"
    end

    test "defaults source_system to stripe" do
      fee = Fee.from_payload(base_payload())
      assert fee.source_system == "stripe"
    end

    test "defaults status to pending" do
      fee = Fee.from_payload(base_payload())
      assert fee.status == "pending"
    end

    test "uses stripe_fee_id for source_id" do
      payload = [{:stripe_fee_id, "custom_fee_id"} | base_payload()]
      fee = Fee.from_payload(payload)
      assert fee.source_id == "custom_fee_id"
    end

    test "defaults metadata to empty maps" do
      fee = Fee.from_payload(base_payload())
      assert fee.source_metadata == %{}
      assert fee.metadata == %{}
    end

    test "sets created_at to now when not provided" do
      fee = Fee.from_payload(base_payload())
      assert %DateTime{} = fee.created_at
    end

    test "includes balance transaction linkage" do
      payload =
        base_payload() ++
          [
            balance_transaction_id: "txn_abc",
            payout_id: "po_xyz",
            reporting_category: "fee"
          ]

      fee = Fee.from_payload(payload)
      assert fee.balance_transaction_id == "txn_abc"
      assert fee.payout_id == "po_xyz"
      assert fee.reporting_category == "fee"
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      fee = Fee.from_payload(base_payload())
      map = Fee.to_map(fee)

      assert is_map(map)
      assert map["source_id"] == "fee_123"
      assert map["fee_type"] == "billing"
    end
  end
end
