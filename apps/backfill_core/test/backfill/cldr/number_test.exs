# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Cldr.NumberTest do
  use ExUnit.Case, async: true

  alias Backfill.Cldr.Number

  describe "to_string!/2" do
    test "formats decimals with separators and fixed fractional digits" do
      assert Number.to_string!(Decimal.new("1234567.5"), format: :standard, fractional_digits: 2) ==
               "1,234,567.50"

      assert Number.to_string!(Decimal.new("-1234"), format: :standard, fractional_digits: 2) ==
               "-1,234.00"
    end

    test "formats integer, float, and string input" do
      assert Number.to_string!(1234, format: :standard, fractional_digits: 2) == "1,234.00"
      assert Number.to_string!(1234.5, format: :standard, fractional_digits: 2) == "1,234.50"
      assert Number.to_string!("1234.555", format: :standard, fractional_digits: 2) == "1,234.56"
    end

    test "supports whole-number formatting" do
      assert Number.to_string!(Decimal.new("1234.5"), format: :standard) == "1,235"
    end
  end
end
