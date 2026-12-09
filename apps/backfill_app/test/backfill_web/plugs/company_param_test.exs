# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.CompanyParamTest do
  use BackfillWeb.ConnCase

  alias Backfill.Domains.Platform
  alias Backfill.TenantsFixtures
  alias BackfillWeb.Plugs.CompanyParam

  describe "logged in" do
    setup :register_and_log_in_user

    setup %{user: user} do
      second = TenantsFixtures.tenant_fixture(%{name: "Immo SCI"})

      {:ok, _membership} =
        Platform.create_tenant_user(%{user_id: user.id, tenant_id: second.id, role: :member})

      %{second: second}
    end

    test "switches to a company the user belongs to and drops the parameter", %{
      conn: conn,
      second: second
    } do
      conn = get(conn, "/inbox?company=#{second.id}")

      assert redirected_to(conn) == "/inbox"
      assert get_session(conn, :current_tenant_id) == second.id
    end

    test "keeps the other query parameters", %{conn: conn, second: second} do
      conn = get(conn, "/invoices?status=open&company=#{second.id}")

      assert redirected_to(conn) == "/invoices?status=open"
      assert get_session(conn, :current_tenant_id) == second.id
    end

    test "ignores a company the user does not belong to, without naming it", %{
      conn: conn,
      tenant: tenant
    } do
      stranger = TenantsFixtures.tenant_fixture(%{name: "Secret Corp"})

      for company <- [stranger.id, "not-a-uuid"] do
        response = get(conn, "/inbox?company=#{company}")

        assert redirected_to(response) == "/inbox"
        assert get_session(response, :current_tenant_id) in [nil, tenant.id]
        refute inspect(response.assigns[:flash]) =~ "Secret Corp"
      end
    end

    test "a path starting with // is redirected to the dashboard, never to another host", %{
      user: user,
      second: second
    } do
      conn =
        Phoenix.ConnTest.build_conn(:get, "/inbox?company=#{second.id}")
        |> Map.put(:request_path, "//evil.example/inbox")
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.assign(:current_user, user)
        |> CompanyParam.call([])

      assert redirected_to(conn) == "/dashboard"
    end

    test "a POST carrying company does not switch", %{conn: conn, tenant: tenant, second: second} do
      conn = post(conn, "/companies/switch/#{tenant.id}?company=#{second.id}")

      assert get_session(conn, :current_tenant_id) == tenant.id
    end
  end

  test "logged out, the login return address keeps the company", %{conn: conn} do
    company = Ecto.UUID.generate()
    conn = get(conn, "/inbox?company=#{company}")

    assert redirected_to(conn) =~ "/log-in"
    assert URI.decode_www_form(redirected_to(conn)) =~ "company=#{company}"
  end
end
