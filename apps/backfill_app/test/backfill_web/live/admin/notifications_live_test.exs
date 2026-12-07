# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.NotificationsLiveTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.AccountsFixtures
  alias Backfill.Notifications
  alias Backfill.Repo

  defp make_system_admin(user) do
    user
    |> Ecto.Changeset.change(is_system_admin: true)
    |> Repo.update!()
  end

  defp setup_system_admin(%{conn: conn}) do
    {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
    user = make_system_admin(user)
    conn = log_in_user(conn, user, tenant, tenant_user)
    %{conn: conn, user: user, tenant: tenant, tenant_user: tenant_user}
  end

  defp create_notification(tenant_id, attrs) do
    default = %{
      type: :app_update,
      severity: :info,
      title: "Test notification #{System.unique_integer([:positive])}",
      body: "Test body"
    }

    {:ok, notification} = Notifications.notify!(tenant_id, Map.merge(default, attrs))
    notification
  end

  describe "index" do
    setup :setup_system_admin

    test "renders notifications list", %{conn: conn, tenant: tenant} do
      _n = create_notification(tenant.id, %{title: "Deploy complete"})

      {:ok, _view, html} = live(conn, "/admin/notifications")
      assert html =~ "Notifications"
      assert html =~ "Deploy complete"
    end

    test "search filters notifications", %{conn: conn, tenant: tenant} do
      create_notification(tenant.id, %{title: "Searchable alert"})

      {:ok, view, _html} = live(conn, "/admin/notifications")

      html =
        view
        |> element("form[phx-change=search]")
        |> render_change(%{search: "Searchable"})

      assert html =~ "Searchable alert"

      html =
        view
        |> element("form[phx-change=search]")
        |> render_change(%{search: "zzz_nonexistent_zzz"})

      refute html =~ "Searchable alert"
    end

    test "filter_type filters by notification type", %{conn: conn, tenant: tenant} do
      create_notification(tenant.id, %{type: :import_failed, title: "Import broke"})
      create_notification(tenant.id, %{type: :app_update, title: "App updated"})

      {:ok, view, _html} = live(conn, "/admin/notifications")

      html =
        view
        |> element("form[phx-change=filter_type]")
        |> render_change(%{type: "import_failed"})

      assert html =~ "Import broke"
      refute html =~ "App updated"
    end

    test "filter_severity filters by severity", %{conn: conn, tenant: tenant} do
      create_notification(tenant.id, %{severity: :critical, title: "Critical issue"})
      create_notification(tenant.id, %{severity: :info, title: "Info notice"})

      {:ok, view, _html} = live(conn, "/admin/notifications")

      html =
        view
        |> element("form[phx-change=filter_severity]")
        |> render_change(%{severity: "critical"})

      assert html =~ "Critical issue"
      refute html =~ "Info notice"
    end

    test "filter_tenant filters by tenant", %{conn: conn, tenant: tenant} do
      create_notification(tenant.id, %{title: "Tenant specific"})

      {:ok, view, _html} = live(conn, "/admin/notifications")

      html =
        view
        |> element("form[phx-change=filter_tenant]")
        |> render_change(%{tenant_id: tenant.id})

      assert html =~ "Tenant specific"

      # Filter by non-existent tenant
      html =
        view
        |> element("form[phx-change=filter_tenant]")
        |> render_change(%{tenant_id: Ecto.UUID.generate()})

      refute html =~ "Tenant specific"
    end

    test "shows empty state when no notifications", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin/notifications")
      assert html =~ "No notifications found"
    end
  end

  describe "send form" do
    setup :setup_system_admin

    test "toggle_send_form shows and hides form", %{conn: conn} do
      {:ok, view, html} = live(conn, "/admin/notifications")
      # The button "Send Notification" is always visible; the form contains "Severity" label
      refute html =~ "Notification title"

      html = render_click(view, "toggle_send_form")
      assert html =~ "Notification title"

      html = render_click(view, "toggle_send_form")
      refute html =~ "Notification title"
    end

    test "load_tenant_users populates user selector", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, "/admin/notifications")
      render_click(view, "toggle_send_form")

      html = render_click(view, "load_tenant_users", %{"tenant_id" => tenant.id})
      # Should show the user dropdown with the admin user's email
      assert html =~ "User (optional)"
    end

    test "load_tenant_users with empty tenant clears users", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/notifications")
      render_click(view, "toggle_send_form")

      html = render_click(view, "load_tenant_users", %{"tenant_id" => ""})
      refute html =~ "User (optional)"
    end

    test "send_notification to single tenant creates notification", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, "/admin/notifications")
      render_click(view, "toggle_send_form")

      html =
        render_click(view, "send_notification", %{
          "tenant_id" => tenant.id,
          "type" => "app_update",
          "severity" => "info",
          "title" => "New feature released",
          "body" => "Check out the new dashboard",
          "link" => "/dashboard",
          "user_id" => ""
        })

      assert html =~ "Notification sent"
      assert html =~ "New feature released"
    end

    test "send_notification to all tenants creates batch", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/notifications")
      render_click(view, "toggle_send_form")

      html =
        render_click(view, "send_notification", %{
          "tenant_id" => "",
          "type" => "app_update",
          "severity" => "warning",
          "title" => "Scheduled maintenance",
          "body" => "System will be down at 2am",
          "link" => "",
          "user_id" => ""
        })

      assert html =~ "Notification sent"
    end
  end

  describe "detail view" do
    setup :setup_system_admin

    test "navigates to notification detail", %{conn: conn, tenant: tenant} do
      n = create_notification(tenant.id, %{title: "Detail test", body: "Detail body"})

      {:ok, _view, html} = live(conn, "/admin/notifications/#{n.id}")
      assert html =~ "Detail test"
      assert html =~ "Detail body"
      assert html =~ "Details"
    end
  end
end
