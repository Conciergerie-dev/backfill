# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.ViewsTest do
  @moduledoc """
  Pure unit tests for Views display helper functions — detail_title and format_datetime.
  """
  use ExUnit.Case, async: true

  alias BackfillWeb.InboxLive.Views

  # ===========================================================================
  # detail_title/2
  # ===========================================================================

  describe "detail_title/2" do
    test "returns merchant_name for bank transactions" do
      detail = %{merchant_name: "Amazon", description: "Purchase"}
      assert Views.detail_title(detail, :bank_transaction) == "Amazon"
    end

    test "falls back to description for bank transactions without merchant_name" do
      detail = %{merchant_name: nil, description: "Wire transfer"}
      assert Views.detail_title(detail, :bank_transaction) == "Wire transfer"
    end

    test "falls back to default string for bank transactions with no name or description" do
      detail = %{merchant_name: nil, description: nil}
      assert Views.detail_title(detail, :bank_transaction) == "Uncategorized Transaction"
    end

    test "returns title for inbox tasks" do
      detail = %{title: "Review invoice import error", task_type: :import_error}
      assert Views.detail_title(detail, :inbox_task) == "Review invoice import error"
    end

    test "returns title for any non-bank-transaction source" do
      detail = %{title: "Some task"}
      assert Views.detail_title(detail, :other_source) == "Some task"
    end
  end

  # ===========================================================================
  # format_datetime/1
  # ===========================================================================

  describe "format_datetime/1" do
    test "returns dash for nil" do
      assert Views.format_datetime(nil) == "-"
    end

    test "formats a DateTime" do
      {:ok, dt, _} = DateTime.from_iso8601("2026-03-15T14:30:00Z")
      result = Views.format_datetime(dt)

      assert result =~ "Mar"
      assert result =~ "15"
      assert result =~ "2026"
      assert result =~ "14:30"
    end

    test "formats a NaiveDateTime" do
      {:ok, ndt} = NaiveDateTime.from_iso8601("2026-01-01T09:00:00")
      result = Views.format_datetime(ndt)

      assert result =~ "Jan"
      assert result =~ "01"
      assert result =~ "2026"
      assert result =~ "09:00"
    end
  end
end
