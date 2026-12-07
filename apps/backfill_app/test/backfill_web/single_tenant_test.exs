# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SingleTenantTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.{Accounts, AccountsFixtures, Repo, TenantsFixtures}
  alias BackfillWeb.TenantResolver

  defmodule OtherCompanyResolver do
    @behaviour TenantResolver
    @impl true
    def resolve_tenant(_id, opts), do: {:ok, Keyword.fetch!(opts, :other_company)}
  end

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    for key <- [:primary_tenant_id, :tenant_resolver_module] do
      previous = Application.fetch_env(:backfill_app, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:backfill_app, key, value)
          :error -> Application.delete_env(:backfill_app, key)
        end
      end)
    end

    Application.put_env(:backfill_app, :primary_tenant_id, tenant.id)
  end

  test "root redirects to the tenant dashboard", %{conn: conn} do
    assert conn |> get(~p"/") |> redirected_to() == ~p"/dashboard"
  end

  test "primary company loads under RLS and remains selected across requests", ctx do
    other = TenantsFixtures.tenant_fixture(%{name: "Other licensed company"})
    {:ok, _user, _membership} = Accounts.create_tenant_user_for_user(ctx.user, other.id)
    conn = put_session(ctx.conn, :current_tenant_id, other.id)
    Repo.clear_tenant()

    assert {:ok, %{id: id}} = TenantResolver.resolve_tenant(other.id)
    assert id == ctx.tenant.id

    {:ok, view, _html} = live(conn, ~p"/dashboard")
    render_async(view, 5_000)
    assert :sys.get_state(view.pid).socket.assigns.selected_tenant.id == ctx.tenant.id
    refute has_element?(view, ~s|a[href*="/companies/switch/#{other.id}"]|)

    switched = post(ctx.conn, ~p"/companies/switch/#{other.id}")
    assert redirected_to(switched) == "/dashboard"
    assert get_session(switched, :current_tenant_id) == ctx.tenant.id
  end

  test "a custom resolver cannot grant a different company to an authenticated view", ctx do
    {user, other, membership} = AccountsFixtures.user_with_tenant_fixture()
    Application.put_env(:backfill_app, :tenant_resolver_module, OtherCompanyResolver)
    assert {:error, :not_found} = TenantResolver.resolve_tenant(nil, other_company: other)

    outsider = log_in_user(build_conn(), user, other, membership)
    assert {:error, {:redirect, %{to: path}}} = live(outsider, ~p"/dashboard")
    assert URI.parse(path).path == "/log-in"
    assert {:ok, _view, _html} = live(outsider, path)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dashboard")
    assert :sys.get_state(view.pid).socket.assigns.selected_tenant.id == ctx.tenant.id
  end

  test "a missing primary company cannot fall back to a different membership", %{conn: conn} do
    Application.put_env(:backfill_app, :primary_tenant_id, Ecto.UUID.generate())
    assert {:error, :not_found} = TenantResolver.resolve_tenant()
    assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/dashboard")
    assert URI.parse(path).path == "/log-in"
    assert {:ok, _view, _html} = live(conn, path)
  end
end
