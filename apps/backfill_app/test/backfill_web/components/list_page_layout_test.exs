# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPageLayoutTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.ListPage.Layout

  describe "list_page_layout/1" do
    test "renders toolbar and header actions once in a shared supplemental actions container" do
      html =
        render_component(&Layout.list_page_layout/1,
          title: "Invoices",
          table: [%{__slot__: :table, inner_block: fn _, _ -> "Table content" end}],
          toolbar: [
            %{__slot__: :toolbar, inner_block: fn _, _ -> "Export CSV" end}
          ],
          header_actions: [
            %{__slot__: :header_actions, inner_block: fn _, _ -> "Saved Views" end}
          ]
        )

      assert html =~ ~s(id="list-page-supplemental-actions")
      assert html =~ ~s(id="list-page-hotkeys")
      assert html =~ ~s(phx-hook="ListPageHotkeys")
      assert html =~ "More actions"
      assert count_occurrences(html, "Export CSV") == 1
      assert count_occurrences(html, "Saved Views") == 1
    end

    test "marks the list hotkey hook active when detail is open" do
      html =
        render_component(&Layout.list_page_layout/1,
          title: "Invoices",
          show_detail: true,
          table: [%{__slot__: :table, inner_block: fn _, _ -> "Table content" end}],
          detail: [%{__slot__: :detail, inner_block: fn _, _ -> "Detail content" end}]
        )

      assert html =~ ~s(id="list-page-hotkeys")
      assert html =~ ~s(data-detail-open="true")
    end

    test "does not render the overflow toggle when there are no toolbar or header actions" do
      html =
        render_component(&Layout.list_page_layout/1,
          title: "Invoices",
          table: [%{__slot__: :table, inner_block: fn _, _ -> "Table content" end}]
        )

      refute html =~ "list-page-supplemental-actions"
      refute html =~ "More actions"
    end
  end

  describe "pagination/1" do
    test "groups the record range and previous/next controls on the right" do
      html =
        render_component(&Layout.pagination/1,
          page: 2,
          total_pages: 4,
          per_page: 25,
          total_count: 100,
          record_name: "entries"
        )

      pagination =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query_by_id("list-page-pagination")

      pagination_html = LazyHTML.to_html(pagination)

      assert pagination_html =~ "justify-end"
      assert pagination_html =~ ~r/Viewing 26–50 of 100 entries.*Previous.*Next/s
    end
  end

  defp count_occurrences(haystack, needle) do
    haystack
    |> String.split(needle)
    |> length()
    |> Kernel.-(1)
  end
end
