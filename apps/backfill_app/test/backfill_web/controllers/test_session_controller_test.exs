# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.TestSessionControllerTest do
  use BackfillWeb.ConnCase

  alias Backfill.TenantsFixtures

  setup :register_and_log_in_user

  test "bootstraps only a real membership and preserves a local return path", %{
    conn: conn,
    user: user,
    tenant: tenant
  } do
    conn =
      get(
        conn,
        "/__test__/session?user_id=#{user.id}&tenant_id=#{tenant.id}&return_to=/reports/balance-sheet"
      )

    assert redirected_to(conn) == "/reports/balance-sheet"
    assert get_session(conn, :current_user_id) == user.id
    assert get_session(conn, :current_tenant_id) == tenant.id
  end

  test "rejects cross-tenant session injection", %{conn: conn, user: user} do
    other_tenant = TenantsFixtures.tenant_fixture(%{name: "Not a Membership"})
    conn = get(conn, "/__test__/session?user_id=#{user.id}&tenant_id=#{other_tenant.id}")
    assert response(conn, :forbidden) == "test actor is not a company member"
  end

  test "rejects requests without both actor identifiers", %{conn: conn} do
    conn = get(conn, "/__test__/session")
    assert response(conn, :bad_request) == "user_id and tenant_id are required"
  end

  test "bootstraps an unauthenticated browser session", %{user: user, tenant: tenant} do
    conn =
      Phoenix.ConnTest.build_conn()
      |> get("/__test__/session?user_id=#{user.id}&tenant_id=#{tenant.id}")

    assert redirected_to(conn) == "/dashboard"
    assert get_session(conn, :current_user_id) == user.id
    assert get_session(conn, :current_tenant_id) == tenant.id
  end

  test "does not permit external redirects", %{conn: conn, user: user, tenant: tenant} do
    conn =
      get(
        conn,
        "/__test__/session?user_id=#{user.id}&tenant_id=#{tenant.id}&return_to=https://example.com"
      )

    assert redirected_to(conn) == "/dashboard"

    conn =
      get(
        conn,
        "/__test__/session?user_id=#{user.id}&tenant_id=#{tenant.id}&return_to=//example.com"
      )

    assert redirected_to(conn) == "/dashboard"

    conn =
      get(
        conn,
        "/__test__/session?user_id=#{user.id}&tenant_id=#{tenant.id}&return_to=%2F%5Cevil.com"
      )

    assert redirected_to(conn) == "/dashboard"
  end
end
