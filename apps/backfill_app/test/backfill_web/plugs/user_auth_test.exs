# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.UserAuthTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.AccountsFixtures

  alias Backfill.Accounts
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Tenants
  alias BackfillWeb.Plugs.UserAuth

  describe "call/2 in test mode" do
    test "assigns user from session", %{conn: conn} do
      {user, tenant, tenant_user} = user_with_tenant_fixture()

      conn =
        conn
        |> Plug.Test.init_test_session(%{
          current_user_id: user.id,
          current_tenant_id: tenant.id
        })
        |> UserAuth.call([])

      assert conn.assigns.current_user.id == user.id
      assert conn.assigns.current_tenant_id == tenant.id
      assert conn.assigns.current_tenant_user.id == tenant_user.id
    end

    test "assigns nil when no session", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(%{})
        |> UserAuth.call([])

      assert conn.assigns.current_user == nil
      assert conn.assigns.current_tenant_id == nil
      assert conn.assigns.current_tenant_user == nil
    end

    test "resolves first tenant when no tenant_id in session", %{conn: conn} do
      {user, _tenant, _tenant_user} = user_with_tenant_fixture()

      conn =
        conn
        |> Plug.Test.init_test_session(%{current_user_id: user.id})
        |> UserAuth.call([])

      assert conn.assigns.current_user.id == user.id
      assert conn.assigns.current_tenant_id != nil
      assert conn.assigns.current_tenant_user != nil
    end

    test "assigns nil for invalid user_id", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(%{current_user_id: Ecto.UUID.generate()})
        |> UserAuth.call([])

      assert conn.assigns.current_user == nil
      assert conn.assigns.current_tenant_id == nil
      assert conn.assigns.current_tenant_user == nil
    end

    test "uses user.default_tenant_id when no tenant_id is in session", %{conn: conn} do
      {user, _first_tenant, _first_tu} = user_with_tenant_fixture()

      {:ok, preferred_tenant} =
        Tenants.create_tenant(%{
          name: "Preferred Co",
          business_type: :llc,
          industry: "Technology"
        })

      {:ok, preferred_tu} =
        Platform.create_tenant_user(%{
          user_id: user.id,
          tenant_id: preferred_tenant.id,
          role: :admin
        })

      {:ok, user} =
        Accounts.update_user_profile(user, %{
          first_name: "Jane",
          last_name: "Doe",
          default_tenant_id: preferred_tenant.id
        })

      conn =
        conn
        |> Plug.Test.init_test_session(%{current_user_id: user.id})
        |> UserAuth.call([])

      assert conn.assigns.current_tenant_id == preferred_tenant.id
      assert conn.assigns.current_tenant_user.id == preferred_tu.id
    end

    test "session tenant_id wins over user.default_tenant_id", %{conn: conn} do
      {user, session_tenant, session_tu} = user_with_tenant_fixture()

      {:ok, default_tenant} =
        Tenants.create_tenant(%{
          name: "Default Co",
          business_type: :llc,
          industry: "Technology"
        })

      {:ok, _} =
        Platform.create_tenant_user(%{
          user_id: user.id,
          tenant_id: default_tenant.id,
          role: :admin
        })

      {:ok, _user} =
        Accounts.update_user_profile(user, %{
          first_name: "Jane",
          last_name: "Doe",
          default_tenant_id: default_tenant.id
        })

      conn =
        conn
        |> Plug.Test.init_test_session(%{
          current_user_id: user.id,
          current_tenant_id: session_tenant.id
        })
        |> UserAuth.call([])

      assert conn.assigns.current_tenant_id == session_tenant.id
      assert conn.assigns.current_tenant_user.id == session_tu.id
    end

    test "falls back to first tenant when user no longer belongs to default_tenant_id",
         %{conn: conn} do
      {user, first_tenant, _first_tu} = user_with_tenant_fixture()

      {:ok, revoked_tenant} =
        Tenants.create_tenant(%{
          name: "Revoked Co",
          business_type: :llc,
          industry: "Technology"
        })

      {:ok, revoked_tu} =
        Platform.create_tenant_user(%{
          user_id: user.id,
          tenant_id: revoked_tenant.id,
          role: :admin
        })

      {:ok, user} =
        Accounts.update_user_profile(user, %{
          first_name: "Jane",
          last_name: "Doe",
          default_tenant_id: revoked_tenant.id
        })

      # Simulate the user's membership being revoked after they set the default.
      Repo.put_tenant(revoked_tenant.id)
      :ok = Platform.destroy_tenant_user(revoked_tu)
      Repo.clear_tenant()

      conn =
        conn
        |> Plug.Test.init_test_session(%{current_user_id: user.id})
        |> UserAuth.call([])

      assert conn.assigns.current_tenant_id == first_tenant.id
    end
  end
end
