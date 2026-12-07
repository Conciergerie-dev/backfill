# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.UtilsTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Utils

  describe "to_boolean/1" do
    test "returns true for boolean true" do
      assert Utils.to_boolean(true) == true
    end

    test "returns false for boolean false" do
      assert Utils.to_boolean(false) == false
    end

    test "returns true for string \"true\"" do
      assert Utils.to_boolean("true") == true
    end

    test "returns false for string \"false\"" do
      assert Utils.to_boolean("false") == false
    end

    test "returns false for nil" do
      assert Utils.to_boolean(nil) == false
    end

    test "returns false for empty string" do
      assert Utils.to_boolean("") == false
    end

    test "returns false for other strings" do
      assert Utils.to_boolean("yes") == false
      assert Utils.to_boolean("1") == false
      assert Utils.to_boolean("True") == false
    end

    test "returns false for integers" do
      assert Utils.to_boolean(1) == false
      assert Utils.to_boolean(0) == false
    end
  end

  describe "from_timestamp/1" do
    test "returns nil for nil input" do
      assert Utils.from_timestamp(nil) == nil
    end

    test "converts unix timestamp to DateTime" do
      dt = Utils.from_timestamp(1_704_067_200)
      assert dt.year == 2024
      assert dt.month == 1
      assert dt.day == 1
    end

    test "converts ISO8601 string to DateTime" do
      dt = Utils.from_timestamp("2024-01-01T12:00:00Z")
      assert dt.year == 2024
      assert dt.month == 1
      assert dt.day == 1
      assert dt.hour == 12
    end

    test "returns nil for invalid string" do
      assert Utils.from_timestamp("invalid") == nil
    end
  end

  describe "cents_to_decimal/1" do
    test "converts integer cents to decimal" do
      result = Utils.cents_to_decimal(1000)
      assert Decimal.eq?(result, Decimal.new("10.00"))
    end

    test "converts string cents to decimal" do
      result = Utils.cents_to_decimal("500")
      assert Decimal.eq?(result, Decimal.new("5.00"))
    end

    test "returns zero for nil" do
      result = Utils.cents_to_decimal(nil)
      assert Decimal.eq?(result, Decimal.new("0"))
    end

    test "returns zero for invalid string" do
      result = Utils.cents_to_decimal("invalid")
      assert Decimal.eq?(result, Decimal.new("0"))
    end
  end
end
