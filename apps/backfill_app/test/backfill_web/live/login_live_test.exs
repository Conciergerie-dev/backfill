# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LoginLiveTest do
  use BackfillWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  test "login offers email and password authentication", %{conn: conn} do
    {:ok, view, _} = live(conn, "/log-in")
    assert has_element?(view, "#login-form[action='/log-in']")
    assert has_element?(view, "input[type=password][name='user[password]']")
    refute has_element?(view, "#google-sign-in")
    assert has_element?(view, "a[href='/reset-password']")
    refute has_element?(view, "a[href='/sign-up']")
  end

  test "password recovery is available to signed-in users", %{conn: conn} do
    user = Backfill.AccountsFixtures.user_fixture()
    {:ok, view, _} = conn |> log_in_user(user) |> live("/reset-password")
    assert has_element?(view, "#request-password-form")
  end

  test "reset page posts password and confirmation", %{conn: conn} do
    {:ok, view, _} = live(conn, "/reset-password/example-token")
    assert has_element?(view, "#reset-password-form")
    assert has_element?(view, "input[name='user[password_confirmation]']")
  end
end
