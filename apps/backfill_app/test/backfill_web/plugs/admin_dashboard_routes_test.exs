# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AdminDashboardRoutesTest do
  use BackfillWeb.ConnCase, async: false

  alias Backfill.AccountsFixtures

  defp make_system_admin(user) do
    user
    |> Ecto.Changeset.change(is_system_admin: true)
    |> Backfill.Repo.update!()
  end

  describe "GET /admin/oban" do
    test "returns 403 for non-admin user", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      conn = log_in_user(conn, user, tenant, tenant_user)

      conn = get(conn, "/admin/oban")
      assert conn.status == 403
    end

    test "returns 403 for unauthenticated user", %{conn: conn} do
      conn = get(conn, "/admin/oban")
      # Unauthenticated requests redirect to login
      assert conn.status in [302, 403]
    end

    test "allows system admin access", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      user = make_system_admin(user)
      conn = log_in_user(conn, user, tenant, tenant_user)

      conn = get(conn, "/admin/oban")
      assert_dashboard_script_allowed(conn)
    end
  end

  describe "GET /admin/dashboard" do
    test "returns 403 for non-admin user", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      conn = log_in_user(conn, user, tenant, tenant_user)

      conn = get(conn, "/admin/dashboard")
      assert conn.status == 403
    end

    test "returns 403 for unauthenticated user", %{conn: conn} do
      conn = get(conn, "/admin/dashboard")
      # Unauthenticated requests redirect to login
      assert conn.status in [302, 403]
    end

    test "allows system admin access", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      user = make_system_admin(user)
      conn = log_in_user(conn, user, tenant, tenant_user)

      conn = get(conn, "/admin/dashboard/home")
      assert_dashboard_script_allowed(conn)
    end
  end

  defp assert_dashboard_script_allowed(conn) do
    assert conn.status == 200
    [policy] = get_resp_header(conn, "content-security-policy")
    script_policy = Enum.find(String.split(policy, "; "), &String.starts_with?(&1, "script-src "))
    refute script_policy =~ "'unsafe-inline'"
    assert [_, nonce] = Regex.run(~r/'nonce-([^']+)'/, script_policy)
    assert conn.resp_body =~ ~s(nonce="#{nonce}")
  end
end
