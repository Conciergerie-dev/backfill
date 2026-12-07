# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.AdminAuthHookTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Accounts
  alias Backfill.Accounts.Authentication
  alias Backfill.AccountsFixtures
  alias Backfill.Repo
  alias BackfillWeb.Live.AdminAuthHook
  alias Phoenix.LiveView.Lifecycle
  alias Phoenix.LiveView.Socket

  defp make_system_admin(user) do
    user
    |> Ecto.Changeset.change(is_system_admin: true)
    |> Backfill.Repo.update!()
  end

  describe "require_system_admin" do
    test "system admin can access /admin", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      user = make_system_admin(user)
      conn = log_in_user(conn, user, tenant, tenant_user)

      {:ok, _view, html} = live(conn, "/admin")
      assert html =~ "Dashboard"
    end

    test "non-admin redirected to /dashboard with error flash", %{conn: conn} do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()
      conn = log_in_user(conn, user, tenant, tenant_user)

      assert {:error, {:redirect, %{to: "/dashboard", flash: flash}}} = live(conn, "/admin")
      assert flash["error"] =~ "don't have access"
    end

    test "unauthenticated user cannot access /admin", %{conn: conn} do
      assert {:error, {:redirect, redirect}} = live(conn, "/admin")
      assert redirect.to =~ "/log-in"
    end
  end

  describe "current authority on connected admin views" do
    setup %{conn: conn} do
      {user, tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()
      user = make_system_admin(user)
      token = Authentication.generate_session_token(user)
      conn = init_test_session(conn, %{"user_token" => token, "current_tenant_id" => tenant.id})
      %{conn: conn, user: user, tenant: tenant, token: token}
    end

    test "embedded views recheck events and messages without a navigation hook", %{
      user: user,
      tenant: tenant,
      token: token
    } do
      socket = %Socket{
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{live_temp: %{}, lifecycle: %Lifecycle{}}
      }

      session = %{"user_token" => token, "current_tenant_id" => tenant.id}

      assert {:cont, socket} =
               AdminAuthHook.on_mount(:require_system_admin, %{}, session, socket)

      assert socket.private.lifecycle.handle_params == []
      assert {:cont, _socket} = Lifecycle.handle_event("embedded-event", %{}, socket)
      assert {:cont, _socket} = Lifecycle.handle_info(:embedded_message, socket)

      user |> Ecto.Changeset.change(is_system_admin: false) |> Repo.update!()

      assert {:halt, event_socket} = Lifecycle.handle_event("embedded-event", %{}, socket)
      assert {:redirect, %{to: "/dashboard"}} = event_socket.redirected
      assert {:halt, message_socket} = Lifecycle.handle_info(:embedded_message, socket)
      assert {:redirect, %{to: "/dashboard"}} = message_socket.redirected
    end

    test "a queued admin event cannot deactivate a user after system privilege removal", %{
      conn: conn,
      user: user
    } do
      {target, _tenant, _membership} = AccountsFixtures.user_with_tenant_fixture()
      {:ok, view, _html} = live(conn, "/admin/users/#{target.id}")

      # Omit logout notifications to exercise the event boundary itself.
      user |> Ecto.Changeset.change(is_system_admin: false) |> Repo.update!()

      render_click(view, "deactivate_user")
      assert_redirect(view, "/dashboard")
      assert Accounts.get_user!(target.id).deactivated_at == nil
    end

    test "navigation rechecks system privilege before loading admin detail", %{
      conn: conn,
      user: user,
      tenant: tenant
    } do
      {:ok, view, _html} = live(conn, "/admin/companies")
      user |> Ecto.Changeset.change(is_system_admin: false) |> Repo.update!()

      render_patch(view, "/admin/companies/#{tenant.id}")
      assert_redirect(view, "/dashboard")
    end

    for path <- ["/admin/oban/jobs", "/admin/dashboard/home"] do
      @dashboard_path path

      test "#{path} rechecks native token revocation before an event", %{
        conn: conn,
        token: token
      } do
        {:ok, view, _html} = live(conn, @dashboard_path)
        Authentication.delete_session_token(token)

        render_hook(view, "security-audit-event", %{})
        assert_redirect(view, "/log-in")
      end

      test "#{path} subscribes to native session invalidation", %{conn: conn, user: user} do
        {:ok, view, _html} = live(conn, @dashboard_path)

        Phoenix.PubSub.broadcast(Backfill.PubSub, "user:#{user.id}", {:force_logout, user.id})

        assert_redirect(view, "/log-in")
      end
    end

    test "an Oban component message cannot cancel a job after system privilege removal", %{
      conn: conn,
      user: user
    } do
      job =
        %{}
        |> Oban.Job.new(worker: Backfill.Workers.CsvExportCleanupWorker, queue: "scheduler")
        |> Oban.insert!()

      {:ok, view, _html} = live(conn, "/admin/oban/jobs")
      user |> Ecto.Changeset.change(is_system_admin: false) |> Repo.update!()

      send(view.pid, {:cancel_job, job})
      assert_redirect(view, "/dashboard")
      assert Repo.get!(Oban.Job, job.id).state == job.state
    end
  end
end
