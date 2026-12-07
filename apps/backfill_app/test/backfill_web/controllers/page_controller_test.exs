# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PageControllerTest do
  use BackfillWeb.ConnCase

  test "GET / redirects to dashboard when not authenticated", %{conn: conn} do
    conn = get(conn, ~p"/")
    # Redirects to dashboard, then LiveView redirects to /log-in via UserAuthHooks
    assert redirected_to(conn) == ~p"/dashboard"
  end
end
