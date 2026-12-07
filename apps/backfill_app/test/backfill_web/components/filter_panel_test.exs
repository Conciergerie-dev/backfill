# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.FilterPanelTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.FilterPanel

  describe "filter_panel/1" do
    test "collapses content below tablet widths and shows active count" do
      html =
        render_component(&FilterPanel.filter_panel/1,
          id: "report-controls",
          label: "Report Controls",
          active_count: 2,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "Controls" end}]
        )

      assert html =~ ~s(id="report-controls")
      assert html =~ ~s(id="report-controls-body")
      assert html =~ "md:hidden"
      assert html =~ "hidden px-4 py-3 md:block"
      assert html =~ "Report Controls"
      assert html =~ "Controls"
      assert html =~ "2"
    end
  end
end
