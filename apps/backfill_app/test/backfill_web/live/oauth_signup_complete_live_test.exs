# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.OAuthSignupCompleteLiveTest do
  use BackfillWeb.ConnCase, async: false

  describe "GET /sign-up/complete" do
    test "redirects to login when oauth_ist missing", %{conn: conn} do
      conn =
        conn
        |> init_test_session(%{"oauth_email" => "test@example.com"})
        |> get(~p"/sign-up/complete")

      assert redirected_to(conn) == ~p"/log-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Ask your Backfill admin"
    end

    test "redirects to login when oauth_email missing", %{conn: conn} do
      conn =
        conn
        |> init_test_session(%{"oauth_ist" => "test_ist_token"})
        |> get(~p"/sign-up/complete")

      assert redirected_to(conn) == ~p"/log-in"
    end

    test "redirects to login when both missing", %{conn: conn} do
      conn =
        conn
        |> init_test_session(%{})
        |> get(~p"/sign-up/complete")

      assert redirected_to(conn) == ~p"/log-in"
    end

    test "redirects to login with a complete oauth signup session", %{conn: conn} do
      conn =
        conn
        |> init_test_session(%{
          "oauth_ist" => "test_ist_token",
          "oauth_email" => "oauth-user@example.com"
        })
        |> get(~p"/sign-up/complete")

      assert redirected_to(conn) == ~p"/log-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Ask your Backfill admin"
    end
  end
end
