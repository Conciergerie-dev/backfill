# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.UploadAuthTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.AccountsFixtures

  alias BackfillWeb.Plugs.UploadAuth

  describe "call/2" do
    test "passes through for admin user on GET request", %{conn: conn} do
      {user, tenant, tenant_user} = user_with_tenant_fixture(%{role: :admin})

      conn =
        conn
        |> Map.put(:method, "GET")
        |> log_in_user(user, tenant, tenant_user)
        |> UploadAuth.call([])

      refute conn.halted
    end

    test "passes through for admin user on POST with valid CSRF", %{conn: conn} do
      {user, tenant, tenant_user} = user_with_tenant_fixture(%{role: :admin})
      token = Plug.CSRFProtection.get_csrf_token()
      state = Plug.CSRFProtection.dump_state()

      conn =
        conn
        |> Map.put(:method, "POST")
        |> log_in_user(user, tenant, tenant_user)
        |> put_private(:plug_skip_csrf_protection, false)
        |> put_session("_csrf_token", state)
        |> put_req_header("x-csrf-token", token)
        |> UploadAuth.call([])

      refute conn.halted
    end

    test "rejects session-authenticated POST without a CSRF token", %{conn: conn} do
      {user, tenant, tenant_user} = user_with_tenant_fixture(%{role: :admin})

      conn =
        conn
        |> Map.put(:method, "POST")
        |> log_in_user(user, tenant, tenant_user)
        |> put_private(:plug_skip_csrf_protection, false)
        |> UploadAuth.call([])

      assert conn.halted
      assert conn.status == 403
      assert %{"error" => "Invalid CSRF token"} = Jason.decode!(conn.resp_body)
    end

    test "rejects session-authenticated member users", %{conn: conn} do
      {user, tenant, tenant_user} = user_with_tenant_fixture(%{role: :member})

      conn =
        conn
        |> Map.put(:method, "GET")
        |> log_in_user(user, tenant, tenant_user)
        |> UploadAuth.call([])

      assert conn.halted
      assert conn.status == 403
      assert %{"error" => "Admin access required"} = Jason.decode!(conn.resp_body)
    end

    test "falls through to ApiAuth for unauthenticated request", %{conn: conn} do
      # No current_user assigned — should attempt API auth
      # Without a valid signature header, ApiAuth will halt with 401
      conn =
        conn
        |> assign(:raw_body, "")
        |> UploadAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end

    test "falls through to ApiAuth when current_user is nil", %{conn: conn} do
      conn =
        conn
        |> assign(:current_user, nil)
        |> assign(:raw_body, "")
        |> UploadAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end
  end
end
