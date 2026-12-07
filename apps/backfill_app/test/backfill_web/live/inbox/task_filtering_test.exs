# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.TaskFilteringTest do
  @moduledoc """
  Pure unit tests for TaskFiltering helper functions.
  """
  use ExUnit.Case, async: true

  alias BackfillWeb.InboxLive.TaskFiltering

  # ===========================================================================
  # format_amount/1
  # ===========================================================================

  describe "format_amount/1" do
    test "returns dash for nil" do
      assert TaskFiltering.format_amount(nil) == "—"
    end

    test "formats a decimal amount" do
      result = TaskFiltering.format_amount(Decimal.new("1234.56"))
      assert result =~ "1,234.56"
    end

    test "formats a string amount" do
      result = TaskFiltering.format_amount("99.99")
      assert result =~ "99.99"
    end

    test "formats zero" do
      result = TaskFiltering.format_amount(Decimal.new("0"))
      assert result =~ "0.00"
    end

    test "formats negative amount" do
      result = TaskFiltering.format_amount(Decimal.new("-50.00"))
      assert result =~ "50.00"
      assert result =~ "-"
    end
  end
end
