# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.SelectionTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Helpers.ListPage.Selection
  alias Phoenix.LiveView.Socket

  test "select-all selects the visible IDs when an equal number of different IDs is selected" do
    socket = %Socket{assigns: %{__changed__: %{}, selected_ids: MapSet.new(["old-page-row"])}}
    socket = Selection.toggle_select_all(socket, ["current-page-row"])
    assert socket.assigns.selected_ids == MapSet.new(["current-page-row"])
    socket = Selection.toggle_select_all(socket, ["current-page-row"])
    assert socket.assigns.selected_ids == MapSet.new()
  end
end
