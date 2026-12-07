# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.PayoutReversalTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Stripe.PayoutReversal

  defp base_payload do
    [
      source_id: "pr_123",
      amount: "2000.00",
      currency: "USD",
      connection_id: "conn-1",
      reversal_type: "payout_failure",
      description: "Payout failed"
    ]
  end

  describe "from_payload/1" do
    test "builds payout reversal from basic payload" do
      pr = PayoutReversal.from_payload(base_payload())

      assert pr.source_id == "pr_123"
      assert Decimal.equal?(pr.amount, Decimal.new("2000.00"))
      assert pr.currency == "USD"
      assert pr.reversal_type == "payout_failure"
    end

    test "defaults status to completed" do
      pr = PayoutReversal.from_payload(base_payload())
      assert pr.status == "completed"
    end

    test "defaults source_system to stripe" do
      pr = PayoutReversal.from_payload(base_payload())
      assert pr.source_system == "stripe"
    end

    test "uses payout_reversal_id for source_id" do
      payload = [{:payout_reversal_id, "custom_pr_id"} | base_payload()]
      pr = PayoutReversal.from_payload(payload)
      assert pr.source_id == "custom_pr_id"
    end

    test "includes failure fields" do
      payload =
        base_payload() ++
          [
            failure_code: "account_closed",
            failure_message: "Bank account closed"
          ]

      pr = PayoutReversal.from_payload(payload)
      assert pr.failure_code == "account_closed"
      assert pr.failure_message == "Bank account closed"
    end

    test "includes payout linkage fields" do
      payload =
        base_payload() ++
          [
            original_payout_id: "po_orig",
            original_payout_source_id: "src_orig",
            subsequent_payout_id: "po_sub"
          ]

      pr = PayoutReversal.from_payload(payload)
      assert pr.original_payout_id == "po_orig"
      assert pr.original_payout_source_id == "src_orig"
      assert pr.subsequent_payout_id == "po_sub"
    end

    test "defaults metadata to empty maps" do
      pr = PayoutReversal.from_payload(base_payload())
      assert pr.source_metadata == %{}
      assert pr.metadata == %{}
    end
  end

  describe "to_map/1" do
    test "returns serializable map" do
      pr = PayoutReversal.from_payload(base_payload())
      map = PayoutReversal.to_map(pr)

      assert is_map(map)
      assert map["source_id"] == "pr_123"
      assert map["reversal_type"] == "payout_failure"
    end
  end
end
