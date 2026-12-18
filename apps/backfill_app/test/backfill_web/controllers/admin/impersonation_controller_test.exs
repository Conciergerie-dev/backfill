# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.ImpersonationControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Accounts
  alias Backfill.Accounts.Authentication
  alias Backfill.AccountsFixtures
  alias Backfill.Admin
  alias Backfill.Domains.Platform
  alias Backfill.Repo

  defp make_system_admin(user) do
    user
    |> Ecto.Changeset.change(is_system_admin: true)
    |> Backfill.Repo.update!()
  end

  defp setup_admin_and_target(%{conn: conn}) do
    # Create admin user
    {admin_user, admin_tenant, admin_tu} = AccountsFixtures.user_with_tenant_fixture()
    admin_user = make_system_admin(admin_user)

    # Create target user
    {target_user, target_tenant, _target_tu} = AccountsFixtures.user_with_tenant_fixture()

    conn = log_in_user(conn, admin_user, admin_tenant, admin_tu)

    %{
      conn: conn,
      admin_user: admin_user,
      admin_tenant: admin_tenant,
      target_user: target_user,
      target_tenant: target_tenant
    }
  end

  describe "POST /admin/impersonate/:user_id" do
    setup :setup_admin_and_target

    test "sets impersonation token and redirects to /dashboard",
         %{conn: conn, target_user: target} do
      conn = post(conn, "/admin/impersonate/#{target.id}")

      assert redirected_to(conn) == "/dashboard"
      assert get_session(conn, :impersonation_token) != nil
    end

    test "uses provided tenant_id when valid",
         %{conn: conn, target_user: target, target_tenant: target_tenant} do
      conn = post(conn, "/admin/impersonate/#{target.id}?tenant_id=#{target_tenant.id}")

      assert redirected_to(conn) == "/dashboard"
      assert get_session(conn, :current_tenant_id) == target_tenant.id
    end

    test "falls back to first membership when no tenant_id",
         %{conn: conn, target_user: target} do
      conn = post(conn, "/admin/impersonate/#{target.id}")

      assert redirected_to(conn) == "/dashboard"
      # Should resolve to the target user's first tenant
      assert get_session(conn, :current_tenant_id) != nil
    end

    test "creates audit log entry for impersonation.start with admin attribution",
         %{conn: conn, admin_user: admin, target_user: target, target_tenant: target_tenant} do
      post(conn, "/admin/impersonate/#{target.id}?tenant_id=#{target_tenant.id}")

      {logs, _total} = Admin.list_audit_logs(action: "impersonation.start")
      log = Enum.find(logs, &(&1.target_id == to_string(target.id)))
      assert log
      assert log.action == "impersonation.start"
      assert log.actor_email == admin.email
      assert metadata_value(log.metadata, "target_user_id") == target.id
      assert metadata_value(log.metadata, "tenant_id") == target_tenant.id
    end
  end

  describe "single-company impersonation" do
    setup :setup_admin_and_target

    setup %{admin_tenant: tenant, admin_user: admin} do
      previous = Application.fetch_env(:backfill_app, :primary_tenant_id)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:backfill_app, :primary_tenant_id, value)
          :error -> Application.delete_env(:backfill_app, :primary_tenant_id)
        end
      end)

      Application.put_env(:backfill_app, :primary_tenant_id, tenant.id)

      conn =
        build_conn()
        |> init_test_session(%{
          "user_token" => Authentication.generate_session_token(admin),
          "current_tenant_id" => tenant.id
        })

      %{conn: conn}
    end

    test "selects the primary membership and the dashboard rechecks the signed target", ctx do
      {:ok, _user, _member} =
        Accounts.create_tenant_user_for_user(ctx.target_user, ctx.admin_tenant.id)

      ctx.target_user
      |> Ecto.Changeset.change(default_tenant_id: ctx.target_tenant.id)
      |> Repo.update!()

      conn = post(ctx.conn, ~p"/admin/impersonate/#{ctx.target_user.id}")
      assert redirected_to(conn) == ~p"/dashboard"
      assert get_session(conn, :current_tenant_id) == ctx.admin_tenant.id
      assert {:ok, view, _html} = live(recycle_conn(conn), ~p"/dashboard")
      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.current_user.id == ctx.target_user.id
      assert assigns.actor.tenant.id == ctx.admin_tenant.id
      assert assigns.real_user.id == ctx.admin_user.id

      assert {:ok, _target} = Admin.deactivate_user(ctx.target_user)
      assert_redirect(view, ~p"/log-in")

      assert {:ok, resumed, _html} = live(recycle_conn(conn), ~p"/dashboard")
      assigns = :sys.get_state(resumed.pid).socket.assigns
      assert assigns.current_user.id == ctx.admin_user.id
      assert is_nil(assigns.impersonating_as)
    end

    test "rejects a different requested company, a pending membership and a deactivated target",
         ctx do
      attrs = %{
        tenant_id: ctx.admin_tenant.id,
        user_id: ctx.target_user.id,
        role: :member,
        invite_status: :pending,
        invited_email: ctx.target_user.email
      }

      invitation = Platform.create_tenant_user!(attrs, tenant: ctx.admin_tenant.id)

      pending = post(ctx.conn, ~p"/admin/impersonate/#{ctx.target_user.id}")
      assert redirected_to(pending) == ~p"/admin/users"
      refute get_session(pending, :impersonation_token)

      assert %{invite_status: :accepted} =
               Accounts.accept_verified_invitation(invitation, ctx.target_user)

      wrong =
        post(
          ctx.conn,
          ~p"/admin/impersonate/#{ctx.target_user.id}?tenant_id=#{ctx.target_tenant.id}"
        )

      assert redirected_to(wrong) == ~p"/admin/users"
      refute get_session(wrong, :impersonation_token)

      assert {:ok, _target} = Admin.deactivate_user(ctx.target_user)

      inactive = post(ctx.conn, ~p"/admin/impersonate/#{ctx.target_user.id}")
      assert redirected_to(inactive) == ~p"/admin/users"
      refute get_session(inactive, :impersonation_token)

      {logs, _total} = Admin.list_audit_logs(action: "impersonation.start")
      refute Enum.any?(logs, &(&1.target_id == ctx.target_user.id))
    end
  end

  describe "DELETE /admin/impersonate" do
    setup :setup_admin_and_target

    test "clears impersonation sessions and redirects to /admin/users",
         %{conn: conn, target_user: target} do
      # Start impersonation first
      conn = post(conn, "/admin/impersonate/#{target.id}")
      conn = recycle_conn(conn)

      # Stop impersonation
      conn = delete(conn, "/admin/impersonate")

      assert redirected_to(conn) == "/admin/users"
      assert get_session(conn, :impersonating_user_id) == nil
      assert get_session(conn, :impersonated_by_user_id) == nil
    end

    test "restores admin's tenant context",
         %{conn: conn, target_user: target, admin_tenant: admin_tenant} do
      conn = post(conn, "/admin/impersonate/#{target.id}")
      conn = recycle_conn(conn)

      conn = delete(conn, "/admin/impersonate")

      # After stopping, the tenant should be restored to admin's tenant
      tenant_id = get_session(conn, :current_tenant_id)
      assert tenant_id == admin_tenant.id
    end

    test "creates audit log entry for impersonation.stop with admin attribution",
         %{conn: conn, admin_user: admin, target_user: target, target_tenant: target_tenant} do
      conn = post(conn, "/admin/impersonate/#{target.id}?tenant_id=#{target_tenant.id}")
      conn = recycle_conn(conn)

      delete(conn, "/admin/impersonate")

      {logs, _total} = Admin.list_audit_logs(action: "impersonation.stop")
      log = Enum.find(logs, &(&1.target_id == to_string(target.id)))

      assert log
      assert log.actor_email == admin.email
      assert metadata_value(log.metadata, "target_user_id") == target.id
      assert metadata_value(log.metadata, "tenant_id") == target_tenant.id
    end
  end

  # Recycle the conn while preserving session data for multi-step flows
  defp recycle_conn(conn) do
    conn
    |> recycle()
    |> Map.put(
      :secret_key_base,
      Application.get_env(:backfill_web, BackfillWeb.Endpoint)[:secret_key_base]
    )
  end

  defp metadata_value(metadata, key) do
    metadata[key] || metadata[String.to_existing_atom(key)]
  rescue
    ArgumentError -> metadata[key]
  end
end
