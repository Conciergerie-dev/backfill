# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.COA.SlotSuggesterTest do
  use ExUnit.Case, async: true

  alias Backfill.COA.SlotSuggester

  describe "suggest_slot/2" do
    test "suggests ar slot for 'Accounts Receivable'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Accounts Receivable", "asset")
      assert suggestion.slot == "ar"
      assert suggestion.confidence == :high
      assert suggestion.reason =~ "accounts receivable"
    end

    test "suggests ar slot for 'A/R' abbreviation" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("A/R", "asset")
      assert suggestion.slot == "ar"
      assert suggestion.confidence == :high
    end

    test "suggests ar slot for 'Receivable' with medium confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Trade Receivable", "asset")
      assert suggestion.slot == "ar"
      assert suggestion.confidence == :medium
    end

    test "suggests ap slot for 'Accounts Payable'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Accounts Payable", "liability")
      assert suggestion.slot == "ap"
      assert suggestion.confidence == :high
    end

    test "suggests ap slot for 'A/P' abbreviation" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("A/P", "liability")
      assert suggestion.slot == "ap"
      assert suggestion.confidence == :high
    end

    test "suggests stripe_clearing slot for 'Stripe Clearing'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Stripe Clearing Account", "asset")
      assert suggestion.slot == "stripe_clearing"
      assert suggestion.confidence == :high
    end

    test "suggests stripe_clearing for 'Stripe Holding'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Stripe Holding", "asset")
      assert suggestion.slot == "stripe_clearing"
      assert suggestion.confidence == :high
    end

    test "suggests stripe_clearing for 'Payment Processor Clearing' with medium confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Payment Processor Clearing", "asset")
      assert suggestion.slot == "stripe_clearing"
      assert suggestion.confidence == :medium
    end

    test "suggests stripe_fees slot for 'Stripe Fee'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Stripe Fee Expense", "expense")
      assert suggestion.slot == "stripe_fees"
      assert suggestion.confidence == :high
    end

    test "suggests stripe_fees for 'Payment Processing Fee'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Payment Processing Fee", "expense")
      assert suggestion.slot == "stripe_fees"
      assert suggestion.confidence == :medium
    end

    test "suggests tax slot for 'Sales Tax'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Sales Tax Payable", "liability")
      assert suggestion.slot == "tax"
      assert suggestion.confidence == :high
    end

    test "suggests tax slot for 'VAT Payable'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("VAT Payable", "liability")
      assert suggestion.slot == "tax"
      assert suggestion.confidence == :high
    end

    test "suggests tax slot for bare GST and VAT account names" do
      for name <- ["GST", "VAT"] do
        assert {:ok, suggestion} = SlotSuggester.suggest_slot(name, "liability")
        assert suggestion.slot == "tax"
        assert suggestion.confidence == :high
      end
    end

    test "suggests revenue slot for 'Revenue'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Product Revenue", "revenue")
      assert suggestion.slot == "revenue"
      assert suggestion.confidence == :medium
    end

    test "suggests revenue slot for 'Subscription Revenue' with high confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Subscription Revenue", "revenue")
      assert suggestion.slot == "revenue"
      assert suggestion.confidence == :high
    end

    test "suggests shipping income slot for shipping revenue accounts" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Shipping Income", "revenue")
      assert suggestion.slot == "shipping_income"
      assert suggestion.confidence == :high
    end

    test "suggests cash slot for 'Cash on Hand'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Cash on Hand", "asset")
      assert suggestion.slot == "cash"
      assert suggestion.confidence == :high
    end

    test "suggests bank slot for 'Checking Account'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Main Checking Account", "asset")
      assert suggestion.slot == "bank"
      assert suggestion.confidence == :medium
    end

    test "suggests credit_card slot for 'Credit Card'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Business Credit Card", "liability")
      assert suggestion.slot == "credit_card"
      assert suggestion.confidence == :high
    end

    test "suggests credit_card slot for 'Amex'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Amex Business", "liability")
      assert suggestion.slot == "credit_card"
      assert suggestion.confidence == :high
    end

    test "suggests owner_equity slot for 'Owner Draw'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Owner Draw", "equity")
      assert suggestion.slot == "owner_equity"
      assert suggestion.confidence == :high
    end

    test "suggests owner_equity slot for 'Shareholder Distribution'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Shareholder Distribution", "equity")
      assert suggestion.slot == "owner_equity"
      assert suggestion.confidence == :high
    end

    test "suggests inventory slot for 'Inventory'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Inventory Asset", "asset")
      assert suggestion.slot == "inventory"
      assert suggestion.confidence == :high
    end

    test "suggests cogs slot for 'Cost of Goods Sold'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Cost of Goods Sold", "expense")
      assert suggestion.slot == "cogs"
      assert suggestion.confidence == :high
    end

    test "suggests cogs slot for 'COGS'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("COGS", "expense")
      assert suggestion.slot == "cogs"
      assert suggestion.confidence == :high
    end

    test "suggests refund_expense slot for 'Refund'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Customer Refund Expense", "expense")
      assert suggestion.slot == "refund_expense"
      assert suggestion.confidence == :high
    end

    test "suggests dispute_expense slot for 'Chargeback'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Chargeback Expense", "expense")
      assert suggestion.slot == "dispute_expense"
      assert suggestion.confidence == :high
    end

    test "suggests discount slot for 'Discount'" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Sales Discount", "revenue")
      assert suggestion.slot == "discount"
      assert suggestion.confidence == :high
    end

    test "suggests shipping cost slot for freight expense accounts" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Freight Expense", "expense")
      assert suggestion.slot == "shipping_cost"
      assert suggestion.confidence == :high
    end

    test "suggests expense slot for 'Uncategorized Expense' with high confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Uncategorized Expense", "expense")
      assert suggestion.slot == "expense"
      assert suggestion.confidence == :high
      assert suggestion.reason =~ "uncategorized expense"
    end

    test "suggests expense slot for 'Miscellaneous Expense' with high confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Miscellaneous Expense", "expense")
      assert suggestion.slot == "expense"
      assert suggestion.confidence == :high
      assert suggestion.reason =~ "miscellaneous expense"
    end

    test "suggests expense slot for 'Other Expense' with medium confidence" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Other Expense", "expense")
      assert suggestion.slot == "expense"
      assert suggestion.confidence == :medium
      assert suggestion.reason =~ "other expense"
    end

    test "returns :none for unrecognized account name without type" do
      assert {:none, nil} = SlotSuggester.suggest_slot("Misc Asset", nil)
    end

    test "returns :none for unrecognized account name with non-matching type" do
      assert {:none, nil} = SlotSuggester.suggest_slot("Misc Asset", "asset")
    end

    test "falls back to type-based suggestion for revenue type" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Miscellaneous Earnings", "revenue")
      assert suggestion.slot == "revenue"
      assert suggestion.confidence == :low
      assert suggestion.reason =~ "type is revenue"
    end

    test "falls back to type-based suggestion for expense type" do
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Miscellaneous", "expense")
      assert suggestion.slot == "expense"
      assert suggestion.confidence == :low
      assert suggestion.reason =~ "type is expense"
    end

    test "is case insensitive" do
      assert {:ok, suggestion1} = SlotSuggester.suggest_slot("ACCOUNTS RECEIVABLE", "asset")
      assert {:ok, suggestion2} = SlotSuggester.suggest_slot("accounts receivable", "asset")
      assert {:ok, suggestion3} = SlotSuggester.suggest_slot("Accounts Receivable", "asset")

      assert suggestion1.slot == "ar"
      assert suggestion2.slot == "ar"
      assert suggestion3.slot == "ar"
    end

    test "prioritizes high confidence matches" do
      # "Accounts Receivable" should match high-confidence pattern before lower ones
      assert {:ok, suggestion} = SlotSuggester.suggest_slot("Accounts Receivable", "asset")
      assert suggestion.confidence == :high
    end
  end

  describe "suggest_slots_bulk/1" do
    test "suggests slots for multiple accounts" do
      accounts = [
        %{id: "1", name: "Accounts Receivable", type: "asset"},
        %{id: "2", name: "Revenue", type: "revenue"},
        %{id: "3", name: "Random Account", type: "asset"}
      ]

      suggestions = SlotSuggester.suggest_slots_bulk(accounts)

      assert suggestions["1"].slot == "ar"
      assert suggestions["2"].slot == "revenue"
      assert suggestions["3"] == nil
    end

    test "handles string keys" do
      accounts = [
        %{"id" => "1", "name" => "Accounts Receivable", "type" => "asset"},
        %{"id" => "2", "name" => "Revenue", "type" => "revenue"}
      ]

      suggestions = SlotSuggester.suggest_slots_bulk(accounts)

      assert suggestions["1"].slot == "ar"
      assert suggestions["2"].slot == "revenue"
    end

    test "handles empty list" do
      assert SlotSuggester.suggest_slots_bulk([]) == %{}
    end

    test "handles accounts with nil names" do
      accounts = [
        %{id: "1", name: nil, type: "asset"}
      ]

      suggestions = SlotSuggester.suggest_slots_bulk(accounts)
      assert suggestions["1"] == nil
    end
  end

  describe "high_confidence_suggestions/1" do
    test "returns only high confidence matches" do
      accounts = [
        %{id: "1", name: "Accounts Receivable", type: "asset"},
        %{id: "2", name: "Revenue", type: "revenue"},
        %{id: "3", name: "Random Account", type: "asset"}
      ]

      high_conf = SlotSuggester.high_confidence_suggestions(accounts)

      # Only AR is high confidence, Revenue is medium
      assert length(high_conf) == 1
      assert hd(high_conf).id == "1"
      assert hd(high_conf).suggested_slot.slot == "ar"
    end

    test "handles empty list" do
      assert SlotSuggester.high_confidence_suggestions([]) == []
    end

    test "returns empty when no high confidence matches" do
      accounts = [
        %{id: "1", name: "Random Account", type: "asset"},
        %{id: "2", name: "Other Account", type: "asset"}
      ]

      assert SlotSuggester.high_confidence_suggestions(accounts) == []
    end
  end

  describe "check_slot_coverage/2" do
    test "returns complete when all required slots are covered" do
      accounts = [
        %{slot: "ar"},
        %{slot: "revenue"},
        %{slot: "cash"}
      ]

      required = ["ar", "revenue", "cash"]

      assert {:ok, :complete} = SlotSuggester.check_slot_coverage(accounts, required)
    end

    test "returns incomplete with missing slots" do
      accounts = [
        %{slot: "ar"},
        %{slot: "revenue"}
      ]

      required = ["ar", "revenue", "cash", "tax"]

      assert {:incomplete, missing} = SlotSuggester.check_slot_coverage(accounts, required)
      assert "cash" in missing
      assert "tax" in missing
      assert length(missing) == 2
    end

    test "handles string keys" do
      accounts = [
        %{"slot" => "ar"},
        %{"slot" => "revenue"}
      ]

      required = ["ar", "revenue"]

      assert {:ok, :complete} = SlotSuggester.check_slot_coverage(accounts, required)
    end

    test "handles accounts without slots" do
      accounts = [
        %{slot: "ar"},
        %{name: "No Slot Account"}
      ]

      required = ["ar", "revenue"]

      assert {:incomplete, ["revenue"]} = SlotSuggester.check_slot_coverage(accounts, required)
    end

    test "handles empty accounts list" do
      assert {:incomplete, ["ar", "revenue"]} =
               SlotSuggester.check_slot_coverage([], ["ar", "revenue"])
    end

    test "handles empty required list" do
      assert {:ok, :complete} = SlotSuggester.check_slot_coverage([%{slot: "ar"}], [])
    end
  end

  describe "default_required_slots/0" do
    test "returns core required slots" do
      slots = SlotSuggester.default_required_slots()

      assert "ar" in slots
      assert "revenue" in slots
      assert "cash" in slots
      assert length(slots) == 3
    end
  end
end
