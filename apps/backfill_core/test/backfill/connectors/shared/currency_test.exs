# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.CurrencyTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Shared.Currency

  describe "to_decimal/1" do
    test "handles nil" do
      assert Currency.to_decimal(nil) == nil
    end

    test "preserves Decimal precision" do
      result = Currency.to_decimal(Decimal.new("10.555"))
      assert result == Decimal.new("10.555")
    end

    test "handles integer" do
      result = Currency.to_decimal(100)
      assert result == Decimal.new("100")
    end

    test "handles float" do
      result = Currency.to_decimal(10.5)
      assert result == Decimal.new("10.5")
    end

    test "preserves float precision for later currency-aware rounding" do
      result = Currency.to_decimal(10.555)
      assert result == Decimal.new("10.555")
    end

    test "handles string" do
      result = Currency.to_decimal("10.50")
      assert result == Decimal.new("10.50")
    end

    test "handles invalid string" do
      assert Currency.to_decimal("not a number") == nil
    end

    test "handles other types" do
      assert Currency.to_decimal(:atom) == nil
      assert Currency.to_decimal([1, 2, 3]) == nil
    end
  end

  describe "minor_units_to_decimal/2" do
    test "handles nil" do
      assert Currency.minor_units_to_decimal(nil, "USD") == nil
    end

    test "converts two-decimal minor units" do
      result = Currency.minor_units_to_decimal(1000, "USD")
      assert result == Decimal.new("10.00")
    end

    test "converts zero- and three-decimal minor units" do
      assert Currency.minor_units_to_decimal(1234, "JPY") == Decimal.new("1234")
      assert Currency.minor_units_to_decimal(1234, "KWD") == Decimal.new("1.234")
    end

    test "handles zero minor units" do
      result = Currency.minor_units_to_decimal(0, "USD")
      assert result == Decimal.new("0.00")
    end

    test "rejects floating-point minor units" do
      assert Currency.minor_units_to_decimal(1000.5, "USD") == nil
    end
  end

  describe "float_to_decimal/1" do
    test "handles nil" do
      assert Currency.float_to_decimal(nil) == nil
    end

    test "handles float" do
      result = Currency.float_to_decimal(10.5)
      assert result == Decimal.new("10.5")
    end

    test "preserves precision" do
      result = Currency.float_to_decimal(10.555)
      assert result == Decimal.new("10.555")
    end

    test "handles integer as well" do
      result = Currency.float_to_decimal(10)
      assert result == Decimal.new("10")
    end
  end

  describe "safe_add/2" do
    test "adds two decimals" do
      result = Currency.safe_add(Decimal.new("10.00"), Decimal.new("5.00"))
      assert result == Decimal.new("15.00")
    end

    test "handles nil first argument" do
      result = Currency.safe_add(nil, Decimal.new("5.00"))
      assert result == Decimal.new("5.00")
    end

    test "handles nil second argument" do
      result = Currency.safe_add(Decimal.new("10.00"), nil)
      assert result == Decimal.new("10.00")
    end

    test "handles both nil" do
      result = Currency.safe_add(nil, nil)
      assert result == Decimal.new(0)
    end
  end

  describe "sum_decimals/1" do
    test "sums list of decimals" do
      result =
        Currency.sum_decimals([Decimal.new("10.00"), Decimal.new("5.00"), Decimal.new("2.50")])

      assert result == Decimal.new("17.50")
    end

    test "handles nil values in list" do
      result = Currency.sum_decimals([Decimal.new("10.00"), nil, Decimal.new("5.00")])
      assert result == Decimal.new("15.00")
    end

    test "handles empty list" do
      result = Currency.sum_decimals([])
      assert result == Decimal.new(0)
    end
  end
end
