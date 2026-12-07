# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.GlPostingBypassTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.GlPostingBypass

  describe "check/2" do
    test "flags for_create with GL resource alias" do
      contents = """
      defmodule InvoiceLive do
        def save(params) do
          Ash.Changeset.for_create(Finance.Invoice, :create, params)
          |> Ash.create!()
        end
      end
      """

      findings =
        GlPostingBypass.check(
          "apps/backfill_app/lib/backfill_web/live/canonical/invoice.ex",
          contents
        )

      assert length(findings) == 1
      assert hd(findings).rule == "BF003"
      assert hd(findings).severity == :error
    end

    test "flags domain create function calls" do
      contents = """
      defmodule McpTool do
        def run(args) do
          Finance.create_expense(args)
        end
      end
      """

      findings =
        GlPostingBypass.check("apps/backfill_app/lib/backfill_web/mcp/tools/expense.ex", contents)

      assert length(findings) == 1
    end

    test "flags refund receipt and vendor credit direct ingest calls from MCP tools" do
      contents = """
      defmodule McpTool do
        def run(args) do
          Procurement.create_canonical_refund_receipt(args)
          Procurement.create_canonical_vendor_credit(args)
        end
      end
      """

      findings =
        GlPostingBypass.check(
          "apps/backfill_app/lib/backfill_web/mcp/tools/create_refund_receipt.ex",
          contents
        )

      assert length(findings) == 2
      assert Enum.all?(findings, &(&1.message =~ "Direct domain create"))
    end

    test "flags domain update function calls" do
      contents = """
      defmodule McpTool do
        def run(record, args) do
          Finance.update_sales_receipt(record, args)
        end
      end
      """

      findings =
        GlPostingBypass.check(
          "apps/backfill_app/lib/backfill_web/mcp/tools/update_sales_receipt.ex",
          contents
        )

      assert length(findings) == 1
      assert hd(findings).message =~ "Direct domain update"
    end

    test "flags Ash updates in GL web surfaces" do
      contents = """
      defmodule SalesReceiptLive do
        def save(record, attrs) do
          record
          |> Ash.Changeset.for_update(:update, attrs)
          |> Ash.update()
        end
      end
      """

      findings =
        GlPostingBypass.check(
          "apps/backfill_app/lib/backfill_web/live/canonical/sales_receipt_live.ex",
          contents
        )

      assert length(findings) == 2
      assert Enum.all?(findings, &(&1.message =~ "Direct Ash update"))
    end

    test "flags vendor credit updates in GL web surfaces" do
      contents = """
      defmodule VendorCreditTool do
        def run(record, args) do
          Procurement.update_vendor_credit(record, args)
        end
      end
      """

      findings =
        GlPostingBypass.check(
          "apps/backfill_app/lib/backfill_web/mcp/tools/update_vendor_credit.ex",
          contents
        )

      assert length(findings) == 1
      assert hd(findings).message =~ "Direct domain update"
    end

    test "ignores comment lines" do
      contents = """
      defmodule TestLive do
        # Finance.create_expense(args)
      end
      """

      findings =
        GlPostingBypass.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "ignores function definitions" do
      contents = """
      defmodule TestLive do
        def create_expense(args) do
          :ok
        end
      end
      """

      findings =
        GlPostingBypass.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "ignores non-GL resource for_create" do
      contents = """
      defmodule TestLive do
        def save(params) do
          Ash.Changeset.for_create(Platform.User, :create, params)
          |> Ash.create!()
        end
      end
      """

      findings =
        GlPostingBypass.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end
  end
end
