# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.ParsingTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Helpers.ListPage.Parsing

  test "amount parsing requires complete finite decimals and preserves precision" do
    for invalid <- [
          "12abc",
          "1,000",
          "NaN",
          "Infinity",
          "-Infinity",
          Decimal.new("NaN"),
          Decimal.new("Infinity"),
          nil,
          "",
          1.5
        ] do
      assert Parsing.parse_decimal(invalid) == nil
    end

    for valid <- ["12.345", " 12.345 ", Decimal.new("12.345")] do
      assert Decimal.equal?(Parsing.parse_decimal(valid), Decimal.new("12.345"))
    end

    assert Decimal.equal?(Parsing.parse_decimal(12), Decimal.new(12))
  end
end
