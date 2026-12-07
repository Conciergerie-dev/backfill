# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AdminUserRegistrationLiveTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.AccountsFixtures

  describe "GET /sign-up" do
    test "redirects unauthenticated users to login", %{conn: conn} do
      conn = get(conn, ~p"/sign-up")

      assert redirected_to(conn) == ~p"/log-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Backfill admin"
    end

    test "redirects authenticated users to dashboard", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      conn = get(conn, ~p"/sign-up")
      assert redirected_to(conn) == ~p"/dashboard"
    end
  end
end
