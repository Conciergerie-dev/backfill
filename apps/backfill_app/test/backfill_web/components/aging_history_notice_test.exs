# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.AgingHistoryNoticeTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.ReportsLive.Components

  test "discloses current-balance fallback for incomplete historical reports" do
    html =
      render_component(&Components.aging_history_notice/1,
        report: %{historical_complete?: false, legacy_document_count: 2}
      )

    notice =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.filter("#aging-history-notice")
      |> LazyHTML.text()

    assert notice =~ "incomplete for 2 documents"
    assert notice =~ "use current balances"
  end

  test "omits the notice when every historical balance is reconstructed" do
    html =
      render_component(&Components.aging_history_notice/1,
        report: %{historical_complete?: true, legacy_document_count: 0}
      )

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.filter("#aging-history-notice")
           |> Enum.empty?()
  end
end
