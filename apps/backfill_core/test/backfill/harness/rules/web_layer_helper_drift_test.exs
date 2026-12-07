# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.WebLayerHelperDriftTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.WebLayerHelperDrift

  describe "check/2" do
    test "flags helper-family proliferation in a LiveView" do
      contents = """
      defmodule BackfillWeb.InvoiceLive do
        def mount(params, session, socket), do: {:ok, socket}

        defp maybe_parse_filters(params), do: params
        defp maybe_parse_page(params), do: params
        defp normalize_dates(params), do: params
        defp build_export_rows(rows), do: rows
        defp load_rows(socket), do: socket
        defp build_summary(rows), do: rows
        defp load_totals(socket), do: socket
        defp maybe_put_flags(socket), do: socket
      end
      """

      findings =
        WebLayerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/live/invoice_live.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "helper-prefixed private clauses"))
    end

    test "flags mixed concerns in an MCP tool" do
      contents = """
      defmodule BackfillWeb.MCP.Tools.SearchInvoices do
        def run(params), do: {:ok, params}

        defp parse_filter(params), do: params
        defp build_query(filters), do: filters
        defp project_results(results), do: results
      end
      """

      findings =
        WebLayerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/mcp/tools/search_invoices.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "mixes request normalization"))
    end

    test "skips API controller files because BF010 covers them" do
      contents = """
      defmodule BackfillWeb.Api.ItemsController do
        def index(conn, params), do: conn

        defp maybe_put_type(attrs, type), do: attrs
        defp maybe_filter_type(query, type), do: query
        defp project_item(item), do: item
      end
      """

      findings =
        WebLayerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/items_controller.ex",
          contents
        )

      assert findings == []
    end

    test "skips split support files" do
      contents = """
      defmodule BackfillWeb.InvoiceLive.Data do
        def load(socket), do: socket

        defp parse_filters(params), do: params
        defp build_query(params), do: params
        defp load_rows(query), do: query
        defp project_invoice(invoice), do: invoice
        defp compact_payload(payload), do: payload
        defp serialize_preview(preview), do: preview
        defp maybe_put_flags(socket), do: socket
        defp normalize_dates(params), do: params
      end
      """

      findings =
        WebLayerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/live/invoice_live/data.ex",
          contents
        )

      assert findings == []
    end
  end
end
