# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.InboxPaneTest do
  use BackfillWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.InboxPane

  describe "inbox_pane/1" do
    test "renders title in header" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "list content" end}]
        )

      assert html =~ "Invoices"
    end

    test "renders empty list state when total_count is 0" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "list content" end}]
        )

      assert html =~ "No items found"
    end

    test "shows create button in header when not searching" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "hero-plus"
    end

    test "shows search input when show_search is true" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          show_search: true,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "Search..."
    end

    test "shows empty detail pane when no selection" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "Select an item"
    end

    test "shows keyboard shortcut handler" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "inbox_keydown"
    end

    test "shows shortcuts modal when show_shortcuts true" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          show_shortcuts: true,
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "Keyboard Shortcuts"
    end

    test "uses custom empty icon for detail pane" do
      html =
        render_component(&InboxPane.inbox_pane/1,
          title: "Invoices",
          total_count: 0,
          empty_icon: "hero-document-currency-dollar",
          list: [%{__slot__: :list, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "hero-document-currency-dollar"
    end
  end

  describe "list_row/1" do
    test "renders with selected styling" do
      html =
        render_component(&InboxPane.list_row/1,
          id: "row-1",
          selected: true,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Row content" end}]
        )

      assert html =~ "bg-primary/10"
    end

    test "renders without selected styling" do
      html =
        render_component(&InboxPane.list_row/1,
          id: "row-1",
          selected: false,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Row content" end}]
        )

      assert html =~ "hover:bg-base-200/50"
      refute html =~ "bg-primary/10"
    end

    test "renders inner_block content" do
      html =
        render_component(&InboxPane.list_row/1,
          id: "row-1",
          selected: false,
          inner_block: [
            %{__slot__: :inner_block, inner_block: fn _, _ -> "Invoice #1234" end}
          ]
        )

      assert html =~ "Invoice #1234"
    end

    test "renders badge slot" do
      html =
        render_component(&InboxPane.list_row/1,
          id: "row-1",
          selected: false,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Row" end}],
          badge: [%{__slot__: :badge, inner_block: fn _, _ -> "Status Badge" end}]
        )

      assert html =~ "Status Badge"
    end
  end
end
