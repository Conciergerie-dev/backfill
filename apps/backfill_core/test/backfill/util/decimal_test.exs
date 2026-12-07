# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Util.DecimalTest do
  use ExUnit.Case, async: true

  alias Backfill.Util.Decimal, as: DecimalUtil

  test "cast/1 returns nil for nil" do
    assert DecimalUtil.cast(nil) == nil
  end

  test "cast/1 returns Decimal unchanged" do
    d = Decimal.new("1.23")
    assert DecimalUtil.cast(d) == d
  end

  test "cast/1 converts integers, floats, and numeric strings" do
    assert DecimalUtil.cast(10) == Decimal.new(10)
    assert DecimalUtil.cast(1.5) == Decimal.from_float(1.5)
    assert DecimalUtil.cast("2.50") == Decimal.new("2.50")
  end

  test "cast/1 returns nil for non-numeric strings" do
    assert DecimalUtil.cast("nope") == nil
  end

  test "cast/2 returns default when cast fails" do
    default = Decimal.new("0")
    assert DecimalUtil.cast(nil, default: default) == default
    assert DecimalUtil.cast("nope", default: default) == default
  end
end
