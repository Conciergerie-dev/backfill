# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.RuleMatcherTest do
  use ExUnit.Case, async: true

  alias Backfill.Policies.RuleMatcher

  describe "match?/2 with category_match" do
    test "matches when category equals" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"category" => "Software"})
    end

    test "matches case-insensitively" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"category" => "software"})
      assert RuleMatcher.match?(config, %{"category" => "SOFTWARE"})
    end

    test "matches with leading/trailing whitespace" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"category" => "  Software  "})
    end

    test "does not match different category" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"category" => "Travel"})
    end

    test "does not match when category is nil" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"category" => nil})
      refute RuleMatcher.match?(config, %{})
    end

    test "matches nested payload structure" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      payload = %{"payload" => %{"category" => "Software"}}
      assert RuleMatcher.match?(config, payload)
    end
  end

  describe "match?/2 with vendor_match" do
    test "matches simple vendor name" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "Amazon"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"vendor_name" => "Amazon"})
    end

    test "matches vendor name with regex pattern" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "AWS|Amazon"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"vendor_name" => "Amazon Web Services"})
      assert RuleMatcher.match?(config, %{"vendor_name" => "AWS"})
      assert RuleMatcher.match?(config, %{"vendor_name" => "Amazon"})
    end

    test "matches case-insensitively" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "amazon"},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"vendor_name" => "AMAZON"})
      assert RuleMatcher.match?(config, %{"vendor_name" => "Amazon"})
    end

    test "does not match different vendor" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "Amazon"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"vendor_name" => "Google"})
    end

    test "does not match when vendor_name is nil or empty" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "Amazon"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"vendor_name" => nil})
      refute RuleMatcher.match?(config, %{"vendor_name" => ""})
      refute RuleMatcher.match?(config, %{"vendor_name" => "   "})
      refute RuleMatcher.match?(config, %{})
    end

    test "handles invalid regex by falling back to exact match" do
      config = %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "[invalid(regex"},
        "target_account_code" => "5200"
      }

      # Falls back to exact string match
      assert RuleMatcher.match?(config, %{"vendor_name" => "[invalid(regex"})
      refute RuleMatcher.match?(config, %{"vendor_name" => "Amazon"})
    end
  end

  describe "match?/2 with amount_threshold" do
    test "matches when amount >= min_amount" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("1000")})
      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("1500")})
    end

    test "does not match when amount < min_amount" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"total_amount" => Decimal.new("999")})
    end

    test "matches when amount <= max_amount" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"max_amount" => 500},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("500")})
      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("100")})
    end

    test "does not match when amount > max_amount" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"max_amount" => 500},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"total_amount" => Decimal.new("501")})
    end

    test "matches when amount is within min and max range" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 100, "max_amount" => 500},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("100")})
      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("300")})
      assert RuleMatcher.match?(config, %{"total_amount" => Decimal.new("500")})
    end

    test "does not match when amount is outside range" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 100, "max_amount" => 500},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"total_amount" => Decimal.new("99")})
      refute RuleMatcher.match?(config, %{"total_amount" => Decimal.new("501")})
    end

    test "handles numeric amount values" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"total_amount" => 1000})
      assert RuleMatcher.match?(config, %{"total_amount" => 1500.50})
    end

    test "handles string amount values" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"total_amount" => "1000"})
      assert RuleMatcher.match?(config, %{"total_amount" => "1500.50"})
    end

    test "uses 'amount' field as fallback" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      assert RuleMatcher.match?(config, %{"amount" => Decimal.new("1500")})
    end

    test "does not match when amount is nil" do
      config = %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"total_amount" => nil})
      refute RuleMatcher.match?(config, %{})
    end
  end

  describe "match?/2 with unknown rule_type" do
    test "returns false for unknown rule_type" do
      config = %{
        "rule_type" => "unknown_type",
        "conditions" => %{},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"category" => "Software"})
    end

    test "returns false when rule_type is missing" do
      config = %{
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, %{"category" => "Software"})
    end
  end

  describe "match?/2 with invalid inputs" do
    test "returns false when config is not a map" do
      refute RuleMatcher.match?(nil, %{"category" => "Software"})
      refute RuleMatcher.match?("invalid", %{"category" => "Software"})
    end

    test "returns false when payload is not a map" do
      config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_code" => "5200"
      }

      refute RuleMatcher.match?(config, nil)
      refute RuleMatcher.match?(config, "invalid")
    end
  end

  describe "get_target_account_code/1" do
    test "returns account code when present" do
      config = %{"target_account_code" => "5200"}
      assert RuleMatcher.get_target_account_code(config) == "5200"
    end

    test "returns nil when account code is missing" do
      assert RuleMatcher.get_target_account_code(%{}) == nil
      assert RuleMatcher.get_target_account_code(%{"target_account_code" => nil}) == nil
    end

    test "returns nil when account code is not a string" do
      assert RuleMatcher.get_target_account_code(%{"target_account_code" => 5200}) == nil
    end
  end

  describe "get_target_account_id/1" do
    test "returns account id when present" do
      config = %{"target_account_id" => "uuid-123"}
      assert RuleMatcher.get_target_account_id(config) == "uuid-123"
    end

    test "returns nil when account id is missing" do
      assert RuleMatcher.get_target_account_id(%{}) == nil
      assert RuleMatcher.get_target_account_id(%{"target_account_id" => nil}) == nil
    end

    test "returns nil when account id is not a string" do
      assert RuleMatcher.get_target_account_id(%{"target_account_id" => 123}) == nil
    end
  end
end
