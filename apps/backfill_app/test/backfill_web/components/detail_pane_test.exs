# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.DetailPaneTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.ListPage.DetailPane

  describe "detail_pane/1" do
    test "offers resizing only when not expanded" do
      attrs = [
        title: "Invoice",
        inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Detail" end}]
      ]

      normal = render_component(&DetailPane.detail_pane/1, attrs)
      assert normal =~ ~s(phx-hook="DetailPane")
      assert normal =~ ~s(data-expanded="false")
      assert normal =~ ~s(aria-label="Resize details pane")

      expanded = render_component(&DetailPane.detail_pane/1, Keyword.put(attrs, :expanded, true))
      assert expanded =~ ~s(data-expanded="true")
      refute expanded =~ "data-detail-pane-resizer"
    end

    test "starts under the global toolbar on narrow screens" do
      html =
        render_component(&DetailPane.detail_pane/1,
          id: "invoice-detail-pane",
          title: "Invoice 1001",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Detail" end}]
        )

      assert html =~ "fixed top-14 bottom-0"
      assert html =~ "md:absolute md:inset-y-0"
    end

    test "does not animate opening or closing" do
      html =
        render_component(&DetailPane.detail_pane/1,
          id: "invoice-detail-pane",
          title: "Invoice 1001",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Detail" end}]
        )

      refute html =~ "animate-detail-pane-in"
      refute html =~ "transition-opacity"
      refute html =~ "transition-all"
      refute html =~ "transition-transform"
      refute html =~ "duration-100"
      refute html =~ "duration-200"
      refute html =~ "scale-95"
      refute html =~ "translate-x-full"
    end

    test "keeps title and actions readable on narrow screens" do
      html =
        render_component(&DetailPane.detail_pane/1,
          id: "ledger-detail-pane",
          title: "Entry #2026-0001",
          breadcrumbs: [{"Ledger", "/ledger"}],
          actions: [
            %{__slot__: :actions, inner_block: fn _, _ -> "Reverse Duplicate" end}
          ],
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Detail" end}]
        )

      assert html =~ "flex flex-col gap-3 sm:flex-row"
      assert html =~ "overflow-x-auto"
      assert html =~ "[&>*]:shrink-0"
      assert html =~ "min-h-0 flex-1 overflow-y-auto pb-8"
    end
  end
end
