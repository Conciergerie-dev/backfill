# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.StaticIconFallbackTest do
  use BackfillWeb.ConnCase, async: true

  test "serves fingerprinted favicon svg paths from the canonical static file", %{conn: conn} do
    conn = get(conn, "/favicon-deadbeef.svg")

    assert response(conn, 200) =~ "<svg"
  end

  test "serves fingerprinted favicon ico paths from the canonical static file", %{conn: conn} do
    conn = get(conn, "/favicon-deadbeef.ico")

    assert response(conn, 200)
  end

  test "serves apple touch precomposed paths from the canonical static file", %{conn: conn} do
    conn = get(conn, "/apple-touch-icon-precomposed.png")

    assert response(conn, 200)
  end

  test "serves fingerprinted apple touch paths from the canonical static file", %{conn: conn} do
    conn = get(conn, "/apple-touch-icon-deadbeef.png")

    assert response(conn, 200)
  end

  test "serves fingerprinted apple touch precomposed paths from the canonical static file", %{
    conn: conn
  } do
    conn = get(conn, "/apple-touch-icon-precomposed-deadbeef.png")

    assert response(conn, 200)
  end
end
