# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MapUtilsTest do
  use ExUnit.Case, async: true

  alias Backfill.MapUtils

  describe "maybe_put/3" do
    test "puts non-nil, non-empty value into map" do
      assert MapUtils.maybe_put(%{}, :key, "hello") == %{key: "hello"}
    end

    test "puts integer value" do
      assert MapUtils.maybe_put(%{}, :count, 42) == %{count: 42}
    end

    test "puts zero value (not blank)" do
      assert MapUtils.maybe_put(%{}, :count, 0) == %{count: 0}
    end

    test "puts false value (not blank)" do
      assert MapUtils.maybe_put(%{}, :active, false) == %{active: false}
    end

    test "puts non-empty list" do
      assert MapUtils.maybe_put(%{}, :items, [1, 2]) == %{items: [1, 2]}
    end

    test "skips nil value" do
      assert MapUtils.maybe_put(%{a: 1}, :b, nil) == %{a: 1}
    end

    test "skips empty string" do
      assert MapUtils.maybe_put(%{a: 1}, :b, "") == %{a: 1}
    end

    test "skips empty list" do
      assert MapUtils.maybe_put(%{a: 1}, :b, []) == %{a: 1}
    end

    test "preserves existing map entries" do
      result = MapUtils.maybe_put(%{existing: "yes"}, :new, "also yes")
      assert result == %{existing: "yes", new: "also yes"}
    end

    test "overwrites existing key" do
      result = MapUtils.maybe_put(%{key: "old"}, :key, "new")
      assert result == %{key: "new"}
    end
  end
end
