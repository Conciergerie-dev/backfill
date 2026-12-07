# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.TenantSetterTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.DataCase, only: [with_rls_role: 1]
  import Backfill.TenantsFixtures
  import Ecto.Query, only: [from: 2]

  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.TenantContext
  alias BackfillWeb.Plugs.TenantSetter

  describe "call/2" do
    test "sets RLS context and loads tenant", %{conn: conn} do
      tenant = tenant_fixture()

      conn =
        conn
        |> assign(:current_tenant_id, tenant.id)
        |> TenantSetter.call([])

      assert conn.assigns.current_tenant.id == tenant.id
    end

    test "clears a previous tenant when no tenant_id is assigned", %{conn: conn} do
      tenant = tenant_fixture()
      query = from(t in Tenant, where: t.id == ^tenant.id, select: t.id)

      with_rls_role(fn ->
        TenantContext.put(tenant.id)
        assert Repo.all(query) == [tenant.id]

        conn = TenantSetter.call(conn, [])

        assert conn.assigns.current_tenant == nil
        assert conn.assigns.actor == nil
        assert TenantContext.current() == nil
        assert Repo.all(query) == []
        assert Repo.current_tenant_id() == nil
      end)
    end

    test "assigns nil for nonexistent tenant", %{conn: conn} do
      conn =
        conn
        |> assign(:current_tenant_id, Ecto.UUID.generate())
        |> TenantSetter.call([])

      assert conn.assigns.current_tenant == nil
    end

    test "scopes database queries to the selected tenant and releases connection context", %{
      conn: conn
    } do
      tenant = tenant_fixture()
      other_tenant = tenant_fixture()
      tenant_ids = [tenant.id, other_tenant.id]

      # Include both fixtures so only database RLS can exclude the other tenant.
      query = from(t in Tenant, where: t.id in ^tenant_ids, select: t.id)

      with_rls_role(fn ->
        for selected_tenant <- [tenant, other_tenant] do
          scoped_conn =
            conn
            |> assign(:current_tenant_id, selected_tenant.id)
            |> TenantSetter.call([])

          assert scoped_conn.assigns.current_tenant.id == selected_tenant.id
          assert TenantContext.current() == selected_tenant.id
          assert Repo.all(query) == [selected_tenant.id]
          assert Repo.current_tenant_id() == nil
        end
      end)
    end

    test "clears RLS context before sending response", %{conn: conn} do
      tenant = tenant_fixture()
      query = from(t in Tenant, where: t.id == ^tenant.id, select: t.id)

      with_rls_role(fn ->
        conn =
          conn
          |> assign(:current_tenant_id, tenant.id)
          |> TenantSetter.call([])

        assert Repo.all(query) == [tenant.id]

        conn = send_resp(conn, 200, "ok")

        assert conn.state == :sent
        assert TenantContext.current() == nil
        assert Repo.all(query) == []
        assert Repo.current_tenant_id() == nil
      end)
    end
  end
end
