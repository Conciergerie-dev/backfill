# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.NotificationsLiveTest do
  use BackfillWeb.ConnCase

  import Backfill.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Backfill.Notifications
  alias Backfill.Repo

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Repo.put_tenant(tenant.id)
    :ok
  end

  test "renders notification history", %{conn: conn, tenant: tenant, user: user} do
    create_notification(tenant.id, user.id, %{title: "Import finished"})

    {:ok, view, _html} = live(conn, ~p"/notifications")

    assert has_element?(view, "#notifications-page")
    assert has_element?(view, "#notification-history")
    assert has_element?(view, "h2", "Import finished")
  end

  test "marks all notifications as read", %{conn: conn, tenant: tenant, user: user} do
    create_notification(tenant.id, user.id, %{title: "First"})
    create_notification(tenant.id, user.id, %{title: "Second"})

    assert Notifications.unread_count(tenant.id, user.id) == 2

    {:ok, view, _html} = live(conn, ~p"/notifications")

    view
    |> element("#mark-all-notifications-read")
    |> render_click()

    assert Notifications.unread_count(tenant.id, user.id) == 0
  end

  test "marks a single notification as read", %{conn: conn, tenant: tenant, user: user} do
    {:ok, notification} = create_notification(tenant.id, user.id, %{title: "Read me"})

    {:ok, view, _html} = live(conn, ~p"/notifications")

    view
    |> element(
      "button[phx-click='mark_notification_read_history'][phx-value-id='#{notification.id}']"
    )
    |> render_click()

    assert Notifications.unread_count(tenant.id, user.id) == 0
  end

  test "viewer can mark owned notifications as read", %{tenant: tenant} do
    {viewer, tenant_user} = add_user_to_tenant(tenant, role: :viewer)
    {:ok, notification} = create_notification(tenant.id, viewer.id, %{title: "Viewer read me"})

    conn =
      build_conn()
      |> log_in_user(viewer, tenant, tenant_user)

    {:ok, view, _html} = live(conn, ~p"/notifications")

    view
    |> element(
      "button[phx-click='mark_notification_read_history'][phx-value-id='#{notification.id}']"
    )
    |> render_click()

    assert Notifications.unread_count(tenant.id, viewer.id) == 0
  end

  test "navigation opens an owned notification using its stored link", context do
    %{conn: conn, tenant: tenant, user: user} = context
    {:ok, notification} = create_notification(tenant.id, user.id, %{link: "/invoices"})
    {:ok, view, _html} = live(conn, ~p"/notifications")

    render_hook(view, "mark_notification_read", %{"id" => notification.id, "link" => "/settings"})

    assert_redirect(view, "/invoices")
    assert Notifications.unread_count(tenant.id, user.id) == 0
  end

  test "navigation rejects another user's notification in the same tenant", context do
    %{conn: conn, tenant: tenant} = context
    {other_user, _membership} = add_user_to_tenant(tenant, role: :member)
    {:ok, notification} = create_notification(tenant.id, other_user.id, %{link: "/invoices"})
    {:ok, view, _html} = live(conn, ~p"/notifications")

    render_hook(view, "mark_notification_read", %{"id" => notification.id, "link" => "/invoices"})

    assert has_element?(view, "#notifications-page")
    assert has_element?(view, "#flash-error", "Notification could not be opened")
    assert Notifications.unread_count(tenant.id, other_user.id) == 1
  end

  test "navigation rejects a notification from another tenant", %{conn: conn} do
    {other_user, other_tenant, _membership} = user_with_tenant_fixture()
    {:ok, notification} = create_notification(other_tenant.id, other_user.id, %{})
    {:ok, view, _html} = live(conn, ~p"/notifications")

    render_hook(view, "mark_notification_read", %{"id" => notification.id, "link" => "/invoices"})

    assert has_element?(view, "#notifications-page")
    assert has_element?(view, "#flash-error", "Notification could not be opened")
    assert Notifications.unread_count(other_tenant.id, other_user.id) == 1
  end

  test "viewer can read an owned navigation notification with no destination", %{tenant: tenant} do
    {viewer, membership} = add_user_to_tenant(tenant, role: :viewer)
    {:ok, notification} = create_notification(tenant.id, viewer.id, %{})
    conn = log_in_user(build_conn(), viewer, tenant, membership)
    {:ok, view, _html} = live(conn, ~p"/notifications")

    render_hook(view, "mark_notification_read", %{"id" => notification.id})

    assert has_element?(view, "#notifications-page")
    assert Notifications.unread_count(tenant.id, viewer.id) == 0
  end

  defp create_notification(tenant_id, user_id, attrs) do
    Notifications.notify!(
      tenant_id,
      Map.merge(
        %{
          type: :invite_sent,
          title: "Notification",
          body: "Notification body",
          severity: :info,
          user_id: user_id
        },
        attrs
      )
    )
  end
end
