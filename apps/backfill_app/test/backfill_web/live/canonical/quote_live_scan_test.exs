# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.QuoteLiveScanTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  test "the quotes list offers a Scan action that uploads with the quote hint", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotes")

    button = element(view, "button", "Scan")
    assert render(button) =~ "quote"
    assert render(button) =~ "phx:trigger-upload"
  end
end
