# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CompanySwitchControllerTest do
  use BackfillWeb.ConnCase

  alias Backfill.Domains.Platform
  alias Backfill.TenantsFixtures

  setup :register_and_log_in_user

  describe "POST /companies/switch/:tenant_id" do
    test "switches to a tenant the user has access to", %{conn: conn, user: user} do
      # Create a second tenant and give the user access to it
      second_tenant = TenantsFixtures.tenant_fixture(%{name: "Second Company"})

      {:ok, _tenant_user} =
        Platform.create_tenant_user(%{
          user_id: user.id,
          tenant_id: second_tenant.id,
          role: :admin
        })

      # Switch to the second tenant
      conn = post(conn, ~p"/companies/switch/#{second_tenant.id}")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Switched to"
      assert get_session(conn, :current_tenant_id) == second_tenant.id
    end

    test "rejects switching to a tenant the user does not have access to", %{conn: conn} do
      # Create a tenant the user does NOT have access to
      other_tenant = TenantsFixtures.tenant_fixture(%{name: "Other Company"})

      conn = post(conn, ~p"/companies/switch/#{other_tenant.id}")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "don't have access"
    end

    test "rejects switching to non-existent tenant", %{conn: conn} do
      fake_tenant_id = Ecto.UUID.generate()

      conn = post(conn, ~p"/companies/switch/#{fake_tenant_id}")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "don't have access"
    end
  end

  describe "GET /companies/switch/:tenant_id" do
    test "switches via GET with valid signed token", %{conn: conn, user: user} do
      second_tenant = TenantsFixtures.tenant_fixture(%{name: "Second Company"})

      {:ok, _tenant_user} =
        Platform.create_tenant_user(%{
          user_id: user.id,
          tenant_id: second_tenant.id,
          role: :admin
        })

      token = BackfillWeb.CompanySwitchController.sign_switch_token(second_tenant.id)
      conn = get(conn, ~p"/companies/switch/#{second_tenant.id}?token=#{token}")

      assert redirected_to(conn) == ~p"/dashboard"
      assert get_session(conn, :current_tenant_id) == second_tenant.id
    end

    test "rejects GET without token", %{conn: conn} do
      tenant = TenantsFixtures.tenant_fixture(%{name: "Some Company"})
      conn = get(conn, ~p"/companies/switch/#{tenant.id}")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Invalid or expired"
    end

    test "rejects GET with invalid token", %{conn: conn} do
      tenant = TenantsFixtures.tenant_fixture(%{name: "Some Company"})
      conn = get(conn, ~p"/companies/switch/#{tenant.id}?token=bogus")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Invalid or expired"
    end
  end

  describe "session-based tenant resolution" do
    test "user can access multiple tenants via session switching", %{
      conn: conn,
      user: user,
      tenant: original_tenant
    } do
      # Create second and third tenants
      second_tenant = TenantsFixtures.tenant_fixture(%{name: "Second Company"})
      third_tenant = TenantsFixtures.tenant_fixture(%{name: "Third Company"})

      # Give user access to both new tenants
      {:ok, _} =
        Platform.create_tenant_user(
          %{
            user_id: user.id,
            tenant_id: second_tenant.id,
            role: :admin
          },
          tenant: second_tenant.id
        )

      {:ok, _} =
        Platform.create_tenant_user(
          %{
            user_id: user.id,
            tenant_id: third_tenant.id,
            role: :member
          },
          tenant: third_tenant.id
        )

      # Verify user has access to all three
      {:ok, tenant_users} = Backfill.Accounts.list_tenant_users_for_user(user.id)
      assert length(tenant_users) == 3

      # Switch to second tenant
      conn = post(conn, ~p"/companies/switch/#{second_tenant.id}")
      assert get_session(conn, :current_tenant_id) == second_tenant.id

      # Switch to third tenant
      conn = post(conn, ~p"/companies/switch/#{third_tenant.id}")
      assert get_session(conn, :current_tenant_id) == third_tenant.id

      # Switch back to original
      conn = post(conn, ~p"/companies/switch/#{original_tenant.id}")
      assert get_session(conn, :current_tenant_id) == original_tenant.id
    end
  end
end
