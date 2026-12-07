# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DestinationConfigLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.AccountsFixtures

  describe "admin access" do
    setup %{conn: conn} do
      {user, tenant, tenant_user, _actor} = AccountsFixtures.admin_fixture()
      conn = log_in_user(conn, user, tenant, tenant_user)
      Backfill.Repo.put_tenant(tenant.id)
      %{conn: conn, tenant: tenant}
    end

    test "renders page for admin", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/destinations")
      assert html =~ "Export Destinations"
    end

    test "toggle creates new destination when none exists", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/destinations")

      html =
        view
        |> element("button[phx-click='toggle_destination']")
        |> render_click()

      assert html =~ "csv_export"
    end

    test "shows existing destination state", %{conn: conn, tenant: tenant} do
      # Create an enabled destination
      Backfill.Domains.Platform.create_destination(
        %{
          tenant_id: tenant.id,
          destination_type: "csv_export",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

      {:ok, _view, html} = live(conn, ~p"/destinations")
      assert html =~ "csv_export"
      assert html =~ "CSV Export"
    end
  end

  describe "non-admin access" do
    setup %{conn: conn} do
      {user, tenant, tenant_user, _actor} = AccountsFixtures.member_fixture()
      conn = log_in_user(conn, user, tenant, tenant_user)
      %{conn: conn}
    end

    test "redirects non-admin to /", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/destinations")
    end
  end
end
