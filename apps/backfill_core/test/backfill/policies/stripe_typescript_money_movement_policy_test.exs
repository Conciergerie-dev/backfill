# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.StripeTypescriptMoneyMovementPolicyTest do
  use Backfill.DataCase, async: true

  alias Backfill.Policies.{
    AdjustmentPack,
    DisputePack,
    PaymentPack,
    PayoutPack,
    PayoutReversalPack,
    RefundReceiptPack,
    StripeFeePack
  }

  alias Backfill.Resources.CanonicalVersion

  describe "migrated Stripe TypeScript money movement payloads" do
    test "produce balanced journal entries through existing policy packs" do
      config = account_config()

      cases = [
        %{
          label: "payment",
          execute: &PaymentPack.execute/2,
          version: version("finance.payment", "100.00", payment_payload()),
          dimensions: [{"invoice_id", "in_policy_ts"}]
        },
        %{
          label: "refund receipt",
          execute: &RefundReceiptPack.execute/2,
          version: version("finance.refund_receipt", "20.00", refund_receipt_payload()),
          dimensions: [{"payment_id", "pi_policy_ts"}]
        },
        %{
          label: "payout",
          execute: &PayoutPack.execute/2,
          version: version("finance.payout", "78.00", payout_payload()),
          dimensions: [{"payout_id", "po_policy_ts"}]
        },
        %{
          label: "stripe fee",
          execute: &StripeFeePack.execute/2,
          version: version("finance.stripe_fee", "-1.00", stripe_fee_payload()),
          dimensions: [{"fee_id", "txn_policy_fee"}, {"stripe_fee_id", "txn_policy_fee"}]
        },
        %{
          label: "payout reversal",
          execute: &PayoutReversalPack.execute/2,
          version: version("finance.payout_reversal", "5.00", payout_reversal_payload()),
          dimensions: [
            {"payout_reversal_id", "txn_policy_payout_failure"},
            {"original_payout_source_id", "po_failed_policy_ts"}
          ]
        },
        %{
          label: "adjustment",
          execute: &AdjustmentPack.execute/2,
          version: version("finance.adjustment", "-3.00", adjustment_payload()),
          dimensions: [{"adjustment_id", "txn_policy_adjustment"}]
        },
        %{
          label: "dispute",
          execute: &DisputePack.execute/2,
          version: version("finance.dispute", "15.00", dispute_payload()),
          dimensions: [{"dispute_id", "dp_policy_ts"}, {"charge_id", "ch_policy_ts"}]
        }
      ]

      for %{label: label, execute: execute, version: version, dimensions: dimensions} <- cases do
        assert {:ok, %{entry: entry, lines: lines}} = execute.(version, config)

        assert entry.status == :draft
        assert length(lines) == 2
        assert_balanced(lines, label)
        assert_positive_postings(lines, label)
        assert Enum.all?(lines, &(&1.source_version_id == version.id))

        for {key, value} <- dimensions do
          assert Enum.any?(lines, &(Map.get(&1.dimensions, key) == value)),
                 "#{label} should preserve #{key} in policy dimensions"
        end
      end
    end
  end

  defp version(document_type, total_amount, payload) do
    struct(CanonicalVersion, %{
      id: Ecto.UUID.generate(),
      document_id: Ecto.UUID.generate(),
      document_type: document_type,
      currency: payload["currency"] || "USD",
      total_amount: Decimal.new(total_amount),
      document_date: ~D[2026-05-03],
      recorded_at: ~U[2026-05-03 12:00:00Z],
      payload: payload
    })
  end

  defp account_config do
    account_map =
      Map.new(
        [
          "adjustment",
          "ar",
          "bank",
          "cash",
          "clearing",
          "dispute_expense",
          "refund_expense",
          "stripe_clearing",
          "stripe_fees"
        ],
        &{&1, %{id: Ecto.UUID.generate(), code: nil}}
      )

    %{account_map: account_map}
  end

  defp payment_payload do
    %{
      "payment_id" => "pi_policy_ts",
      "charge_id" => "ch_policy_ts",
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "completed",
      "customer_id" => "cus_policy_ts",
      "invoice_id" => "in_policy_ts",
      "payment_method" => "card",
      "payment_method_details" => %{"type" => "card"},
      "balance_transaction_id" => "txn_policy_charge",
      "fee_amount" => "3.00",
      "net_amount" => "97.00",
      "settlement_payout_id" => "po_policy_ts",
      "metadata" => stripe_metadata("payout_reconciliation.poll", "charge")
    }
  end

  defp refund_receipt_payload do
    %{
      "refund_id" => "re_policy_ts",
      "total_amount" => "20.00",
      "currency" => "USD",
      "status" => "succeeded",
      "payment_id" => "pi_policy_ts",
      "original_payment_currency" => "USD",
      "charge_id" => "ch_policy_ts",
      "reason" => "requested_by_customer",
      "balance_transaction_id" => "txn_policy_refund",
      "net_amount" => "-20.00",
      "settlement_payout_id" => "po_policy_ts",
      "metadata" => stripe_metadata("payout_reconciliation.poll", "refund")
    }
  end

  defp payout_payload do
    %{
      "payout_id" => "po_policy_ts",
      "amount" => "78.00",
      "currency" => "USD",
      "status" => "paid",
      "method" => "standard",
      "type" => "bank_account",
      "balance_transaction_id" => "txn_policy_payout",
      "gross_amount" => "100.00",
      "fees_amount" => "3.00",
      "refunds_amount" => "-20.00",
      "adjustments_amount" => "1.00",
      "unmapped_amount" => "0.00",
      "transaction_count" => 5,
      "balance_transaction_ids" => [
        "txn_policy_charge",
        "txn_policy_refund",
        "txn_policy_fee",
        "txn_policy_payout_failure",
        "txn_policy_adjustment"
      ],
      "reconciled" => true,
      "reconciliation_valid" => true,
      "metadata" => stripe_metadata("payout_reconciliation.poll", "payout")
    }
  end

  defp stripe_fee_payload do
    %{
      "stripe_fee_id" => "txn_policy_fee",
      "fee_type" => "billing",
      "status" => "available",
      "currency" => "USD",
      "amount" => "-1.00",
      "description" => "Stripe billing fee",
      "balance_transaction_id" => "txn_policy_fee",
      "payout_id" => "po_policy_ts",
      "settlement_payout_id" => "po_policy_ts",
      "metadata" => stripe_metadata("payout_reconciliation.poll", "stripe_fee")
    }
  end

  defp payout_reversal_payload do
    %{
      "payout_reversal_id" => "txn_policy_payout_failure",
      "reversal_type" => "failure",
      "status" => "completed",
      "currency" => "USD",
      "amount" => "5.00",
      "description" => "Payout failed",
      "original_payout_source_id" => "po_failed_policy_ts",
      "balance_transaction_id" => "txn_policy_payout_failure",
      "payout_id" => "po_policy_ts",
      "metadata" => stripe_metadata("payout_reconciliation.poll", "payout_failure")
    }
  end

  defp adjustment_payload do
    %{
      "adjustment_id" => "txn_policy_adjustment",
      "adjustment_type" => "correction",
      "status" => "available",
      "currency" => "USD",
      "amount" => "-3.00",
      "description" => "Manual correction",
      "reason" => "Manual correction",
      "balance_transaction_id" => "txn_policy_adjustment",
      "payout_id" => "po_policy_ts",
      "metadata" => stripe_metadata("payout_reconciliation.poll", "adjustment")
    }
  end

  defp dispute_payload do
    %{
      "dispute_id" => "dp_policy_ts",
      "charge_id" => "ch_policy_ts",
      "payment_intent_id" => "pi_policy_ts",
      "status" => "lost",
      "reason" => "fraudulent",
      "currency" => "USD",
      "amount" => "15.00",
      "balance_transaction_id" => "txn_policy_dispute",
      "net_amount" => "-15.00",
      "metadata" => stripe_metadata("disputes.poll", "dispute")
    }
  end

  defp stripe_metadata(stream, type) do
    %{
      "backfill" => %{"provenance" => %{"stream" => stream}},
      "stripe" => %{
        "source" => stream,
        "balance_transaction_type" => type
      }
    }
  end

  defp assert_balanced(lines, label) do
    debits = total(lines, :debit_amount)
    credits = total(lines, :credit_amount)

    assert Decimal.equal?(debits, credits),
           "#{label} debits #{Decimal.to_string(debits)} should equal credits #{Decimal.to_string(credits)}"
  end

  defp assert_positive_postings(lines, label) do
    for line <- lines, field <- [:debit_amount, :credit_amount] do
      amount = Map.get(line, field)

      if amount do
        assert Decimal.gt?(amount, Decimal.new("0")),
               "#{label} #{field} should be posted as a positive amount"
      end
    end
  end

  defp total(lines, field) do
    lines
    |> Enum.map(&(Map.get(&1, field) || Decimal.new("0")))
    |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)
  end
end
