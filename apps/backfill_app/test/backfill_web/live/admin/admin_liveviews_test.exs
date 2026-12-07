# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.AdminLiveviewsTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Accounts.Authentication
  alias Backfill.AccountsFixtures
  alias Backfill.Admin
  alias Backfill.Domains.Platform
  alias Backfill.TenantsFixtures
  alias Backfill.TokenSalts

  defp make_system_admin(user) do
    user
    |> Ecto.Changeset.change(is_system_admin: true)
    |> Backfill.Repo.update!()
  end

  defp setup_system_admin(%{conn: conn}) do
    {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
    user = make_system_admin(user)
    conn = log_in_user(conn, user, tenant, tenant_user)
    %{conn: conn, user: user, tenant: tenant, tenant_user: tenant_user}
  end

  defp setup_regular_user(%{conn: conn}) do
    {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
    conn = log_in_user(conn, user, tenant, tenant_user)
    %{conn: conn, user: user, tenant: tenant, tenant_user: tenant_user}
  end

  describe "access control" do
    setup :setup_regular_user

    test "non-admin redirected from /admin", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/admin")
    end

    test "non-admin redirected from /admin/companies", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/admin/companies")
    end

    test "non-admin redirected from /admin/users", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/admin/users")
    end

    test "non-admin redirected from /admin/feature-flags", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/admin/feature-flags")
    end

    test "non-admin redirected from /admin/provision", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/admin/provision")
    end
  end

  describe "DashboardLive" do
    setup :setup_system_admin

    test "renders dashboard with stat cards", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin")
      assert html =~ "Dashboard"
      assert html =~ "Total Companies"
      assert html =~ "Total Users"
      assert html =~ "System Admins"
    end

    test "shows quick links to admin sections", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin")
      assert html =~ "Quick Links"
      assert html =~ "/admin/companies"
      assert html =~ "/admin/provision"
      assert html =~ "/admin/users"
      assert html =~ "/admin/feature-flags"
      assert html =~ "/admin/audit-log"
    end
  end

  describe "ProvisionLive" do
    setup :setup_system_admin

    test "renders account provisioning form", %{conn: conn} do
      conn = get(conn, "/admin/provision")
      html = html_response(conn, 200)

      assert html =~ "Provision Account"
      assert html =~ "account-provision-form"
      assert html =~ "Initial admin invite email"
      assert html =~ "pending-invites-panel"
    end

    test "provisioning while impersonating uses the real administrator's current authority", %{
      conn: conn,
      user: admin
    } do
      {target, target_tenant, _membership} =
        AccountsFixtures.user_with_tenant_fixture(%{role: :viewer})

      token =
        Phoenix.Token.sign(BackfillWeb.Endpoint, TokenSalts.salt!(:impersonation), %{
          admin_id: admin.id,
          target_id: target.id,
          tenant_id: target_tenant.id
        })

      conn = put_session(conn, :impersonation_token, token)
      {:ok, view, _html} = live(conn, "/admin/provision")
      email = "provision-#{System.unique_integer([:positive])}@example.com"

      view
      |> form("#account-provision-form", %{
        "account" => %{
          "company_name" => "Provisioned while impersonating",
          "invite_email" => email
        }
      })
      |> render_submit()

      assert has_element?(view, "#account-provision-result")
      {invites, _count} = Admin.list_pending_invites()
      invite = Enum.find(invites, &(&1.invited_email == email))
      assert invite

      membership =
        Platform.get_tenant_user!(invite.id, tenant: invite.tenant_id, authorize?: false)

      assert membership.invited_by_user_id == admin.id

      {logs, _total} = Admin.list_audit_logs(action: "company.provision")
      log = Enum.find(logs, &(&1.target_id == invite.tenant_id))
      assert log.actor_email == admin.email
    end
  end

  describe "CompaniesLive" do
    setup :setup_system_admin

    test "lists companies", %{conn: conn, tenant: tenant} do
      {:ok, _view, html} = live(conn, "/admin/companies")
      assert html =~ "Companies"
      assert html =~ tenant.name
    end

    test "search filters companies", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, "/admin/companies")

      html = view |> element("form[phx-change=search]") |> render_change(%{search: tenant.name})
      assert html =~ tenant.name

      html =
        view
        |> element("form[phx-change=search]")
        |> render_change(%{search: "zzz_nonexistent_zzz"})

      refute html =~ tenant.name
    end

    test "navigates to company detail", %{conn: conn, tenant: tenant} do
      {:ok, _view, html} = live(conn, "/admin/companies/#{tenant.id}")
      assert html =~ tenant.name
      assert html =~ "Details"
      assert html =~ "Members"
    end

    test "company editing works without billing controls", %{
      conn: conn,
      tenant: tenant
    } do
      {:ok, view, _html} = live(conn, "/admin/companies/#{tenant.id}")
      refute has_element?(view, "[phx-click=deactivate_company]")
      view |> element("[phx-click=edit]") |> render_click()
      refute has_element?(view, "select[name=subscription_status]")
      view |> form("form[phx-submit=save]", %{name: "Renamed company"}) |> render_submit()
      updated = Admin.get_tenant!(tenant.id)
      assert updated.name == "Renamed company"
      assert updated.id == tenant.id
    end

    test "a native system-admin session can rename a company outside its selected tenant", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      other_tenant = TenantsFixtures.tenant_fixture()
      token = Authentication.generate_session_token(user)

      conn =
        conn
        |> clear_session()
        |> init_test_session(%{
          "user_token" => token,
          "current_tenant_id" => tenant.id
        })

      {:ok, view, _html} = live(conn, "/admin/companies/#{other_tenant.id}")
      view |> element("[phx-click=edit]") |> render_click()
      view |> form("#admin-company-edit", %{name: "Cross-company update"}) |> render_submit()

      refute has_element?(view, "#admin-company-edit")
      assert Admin.get_tenant!(other_tenant.id).name == "Cross-company update"
      assert Admin.get_tenant!(tenant.id).name == tenant.name
      {logs, _total} = Admin.list_audit_logs(action: "company.update")
      assert Enum.find(logs, &(&1.target_id == other_tenant.id)).actor_email == user.email
    end

    test "company editing while impersonating is attributed to the real administrator", %{
      conn: conn,
      user: admin
    } do
      {target, target_tenant, _membership} =
        AccountsFixtures.user_with_tenant_fixture(%{role: :viewer})

      token =
        Phoenix.Token.sign(BackfillWeb.Endpoint, TokenSalts.salt!(:impersonation), %{
          admin_id: admin.id,
          target_id: target.id,
          tenant_id: target_tenant.id
        })

      conn = put_session(conn, :impersonation_token, token)
      {:ok, view, _html} = live(conn, "/admin/companies/#{target_tenant.id}")
      view |> element("[phx-click=edit]") |> render_click()

      view
      |> form("#admin-company-edit", %{name: "Admin update while impersonating"})
      |> render_submit()

      assert Admin.get_tenant!(target_tenant.id).name == "Admin update while impersonating"
      {logs, _total} = Admin.list_audit_logs(action: "company.update")
      assert Enum.find(logs, &(&1.target_id == target_tenant.id)).actor_email == admin.email
    end
  end

  describe "UsersLive" do
    setup :setup_system_admin

    test "lists users", %{conn: conn, user: user} do
      {:ok, _view, html} = live(conn, "/admin/users")
      assert html =~ "Users"
      assert html =~ user.email
    end

    test "search filters users", %{conn: conn} do
      # Create a distinct target user to search for (avoids matching logged-in admin in header)
      {target, _t, _tu} =
        AccountsFixtures.user_with_tenant_fixture(%{email: "searchable_target@example.com"})

      {:ok, view, _html} = live(conn, "/admin/users")

      html =
        view
        |> element("form[phx-change=search]")
        |> render_change(%{search: "searchable_target"})

      assert html =~ target.email

      html =
        view
        |> element("form[phx-change=search]")
        |> render_change(%{search: "zzz_nonexistent_zzz"})

      refute html =~ target.email
    end

    test "navigates to user detail", %{conn: conn, user: user} do
      {:ok, _view, html} = live(conn, "/admin/users/#{user.id}")
      assert html =~ user.email
      assert html =~ "Details"
      assert html =~ "Company Memberships"
    end

    test "deactivate_user event deactivates user", %{conn: conn} do
      {target, _target_tenant, _tu} = AccountsFixtures.user_with_tenant_fixture()
      {:ok, view, _html} = live(conn, "/admin/users/#{target.id}")

      html = render_click(view, "deactivate_user")
      assert html =~ "User deactivated"
      assert html =~ "Deactivated"
    end

    test "reactivate_user event reactivates user", %{conn: conn} do
      {target, _tenant, _tu} = AccountsFixtures.user_with_tenant_fixture()
      {:ok, deactivated} = Admin.deactivate_user(target)

      {:ok, view, _html} = live(conn, "/admin/users/#{deactivated.id}")
      html = render_click(view, "reactivate_user")
      assert html =~ "User reactivated"
    end
  end

  describe "FeatureFlagsLive" do
    setup :setup_system_admin

    test "shows the empty state when no flags are defined", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin/feature-flags")
      assert html =~ "Feature Flags"
      assert html =~ "No feature flags defined in code"
      refute html =~ "company_import"
    end
  end

  describe "AuditLogLive" do
    setup :setup_system_admin

    test "renders audit log entries", %{conn: conn, user: user} do
      Admin.log_action(user.id, "test.action", "user", user.id, %{note: "hello"})

      {:ok, _view, html} = live(conn, "/admin/audit-log")
      assert html =~ "Audit Log"
      assert html =~ "test.action"
      assert html =~ user.email
    end
  end
end
