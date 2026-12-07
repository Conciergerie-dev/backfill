# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.UserSessionControllerTest do
  use BackfillWeb.ConnCase, async: false
  import Backfill.AccountsFixtures
  alias Backfill.Accounts.{Authentication, User}
  alias Backfill.Accounts.TOTP
  @password "a sufficiently long password"

  setup do
    if :ets.whereis(:rate_limit_counters) != :undefined,
      do: :ets.delete_all_objects(:rate_limit_counters)

    :ok
  end

  test "password login renews session, preserves safe return path, and logout revokes token", %{
    conn: conn
  } do
    {user, _, _} = user_with_tenant_fixture()

    user
    |> User.password_changeset(%{password: @password, password_confirmation: @password})
    |> Backfill.Repo.update!()

    conn =
      conn
      |> init_test_session(%{return_to: "/invoices", unrelated: "old"})
      |> post("/log-in", %{user: %{email: user.email, password: @password}})

    assert redirected_to(conn) == "/invoices"
    token = get_session(conn, :user_token)
    assert Authentication.get_user_by_session_token(token).id == user.id
    refute get_session(conn, :unrelated)
    conn = conn |> recycle() |> delete("/log-out")
    assert redirected_to(conn) == "/log-in"
    refute Authentication.get_user_by_session_token(token)
    refute get_session(conn, :user_token)
  end

  test "invalid password never establishes a session", %{conn: conn} do
    user = user_fixture()
    conn = post(conn, "/log-in", %{user: %{email: user.email, password: "wrong"}})
    assert redirected_to(conn) == "/log-in"
    refute get_session(conn, :user_token)
  end

  test "password recovery has the same response for known and unknown accounts", %{conn: conn} do
    user = user_fixture()
    known = post(conn, "/reset-password", %{user: %{email: user.email}})
    unknown = post(build_conn(), "/reset-password", %{user: %{email: "unknown@example.com"}})
    assert redirected_to(known) == redirected_to(unknown)

    assert Phoenix.Flash.get(known.assigns.flash, :info) ==
             Phoenix.Flash.get(unknown.assigns.flash, :info)

    refute get_session(known, :user_token)
  end

  test "mail-free recovery gives operator guidance without revealing account existence", %{
    conn: conn
  } do
    previous = Application.fetch_env!(:backfill_core, Backfill.Mailer)

    Application.put_env(:backfill_core, Backfill.Mailer,
      adapter: Backfill.MailDelivery.DisabledAdapter
    )

    on_exit(fn -> Application.put_env(:backfill_core, Backfill.Mailer, previous) end)
    user = user_fixture()

    for email <- [user.email, "unknown@example.com"] do
      result = post(conn, "/reset-password", %{user: %{email: email}})
      assert redirected_to(result) == "/reset-password"
      assert Phoenix.Flash.get(result.assigns.flash, :info) =~ "Backfill admin"
    end

    assert Backfill.Repo.aggregate(Backfill.Accounts.UserToken, :count) == 0
  end

  test "MFA accounts do not get a full session until the code is verified", %{conn: conn} do
    user = user_fixture()
    secret = TOTP.generate_secret()

    user
    |> User.password_changeset(%{password: @password, password_confirmation: @password})
    |> Ecto.Changeset.change(totp_enabled: true, totp_secret: secret)
    |> Backfill.Repo.update!()

    conn = post(conn, "/log-in", %{user: %{email: user.email, password: @password}})
    assert redirected_to(conn) == "/two-factor"
    refute get_session(conn, :user_token)
    code = TOTP.code(secret, div(System.system_time(:second), 30))
    conn = conn |> recycle() |> post("/two-factor", %{user: %{code: code}})
    assert Authentication.get_user_by_session_token(get_session(conn, :user_token)).id == user.id
    refute get_session(conn, :pending_mfa)
  end
end
