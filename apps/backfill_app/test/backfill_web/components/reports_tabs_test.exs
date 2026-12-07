# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ReportsTabsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.ReportsLive.Components

  describe "report_tabs/1" do
    test "renders a mobile dropdown switcher and desktop tabs" do
      html =
        render_component(&Components.report_tabs/1,
          active: :balance_sheet,
          preset: "last_month",
          method: "cash"
        )

      assert html =~ ~s(id="report-tab-switcher")
      assert html =~ "md:hidden"
      assert html =~ "md:inline-flex"
      assert html =~ "w-[calc(100vw-3rem)]"
      assert html =~ "px-4 py-3 text-base"
      refute html =~ "max-w-xs"
      assert html =~ "Balance Sheet"
      assert html =~ "P&amp;L by Class"
      assert html =~ "Revenue Collection"
    end
  end
end
