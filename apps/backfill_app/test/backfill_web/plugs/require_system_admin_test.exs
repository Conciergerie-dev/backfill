# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RequireSystemAdminTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.AccountsFixtures

  alias BackfillWeb.Plugs.RequireSystemAdmin

  describe "call/2" do
    test "passes through for system admin", %{conn: conn} do
      {user, _tenant, _tenant_user} = user_with_tenant_fixture()

      user =
        user
        |> Ecto.Changeset.change(is_system_admin: true)
        |> Backfill.Repo.update!()

      conn =
        conn
        |> assign(:current_user, user)
        |> RequireSystemAdmin.call([])

      refute conn.halted
    end

    test "returns 403 for non-admin user", %{conn: conn} do
      {user, _tenant, _tenant_user} = user_with_tenant_fixture()

      conn =
        conn
        |> bypass_through(BackfillWeb.Router, [:browser])
        |> get("/")
        |> assign(:current_user, user)
        |> RequireSystemAdmin.call([])

      assert conn.halted
      assert conn.status == 403
      refute conn.resp_body =~ "id=\"assistant-host\""
    end

    test "forbidden pages do not mount the assistant for an authenticated non-admin", %{
      conn: conn
    } do
      {user, tenant, tenant_user} = user_with_tenant_fixture()

      conn =
        conn
        |> log_in_user(user, tenant, tenant_user)
        |> bypass_through(BackfillWeb.Router, [:browser])
        |> get("/")
        |> RequireSystemAdmin.call([])

      assert conn.assigns.actor.user.id == user.id
      assert conn.halted
      assert conn.status == 403
      refute conn.resp_body =~ "id=\"assistant-host\""
    end

    test "returns 403 when no user assigned", %{conn: conn} do
      conn =
        conn
        |> bypass_through(BackfillWeb.Router, [:browser])
        |> get("/")
        |> assign(:current_user, nil)
        |> RequireSystemAdmin.call([])

      assert conn.halted
      assert conn.status == 403
    end
  end
end
