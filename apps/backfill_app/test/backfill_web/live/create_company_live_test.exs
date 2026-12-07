# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CreateCompanyLiveTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Repo
  alias Backfill.Resources.Tenant

  setup :register_and_log_in_user

  describe "GET /companies/new" do
    test "redirects unauthenticated users to /log-in with return_to" do
      conn = build_conn()

      assert {:error, {:redirect, %{to: "/log-in?return_to=%2Fcompanies%2Fnew"}}} =
               live(conn, ~p"/companies/new")
    end

    test "renders create company form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/companies/new")

      assert html =~ "Create a New Company"
      assert html =~ "Company Name"
      assert html =~ "Create Company"
      assert html =~ "Cancel"
    end
  end

  describe "form validation" do
    test "shows error for empty company name", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/companies/new")

      html =
        view
        |> form("form", %{company_name: ""})
        |> render_submit()

      assert html =~ "Company name is required"
    end

    test "shows error for whitespace-only company name", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/companies/new")

      html =
        view
        |> form("form", %{company_name: "   "})
        |> render_submit()

      assert html =~ "Company name is required"
    end

    test "validate event updates form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/companies/new")

      html =
        view
        |> form("form", %{company_name: "New Corp"})
        |> render_change()

      assert html =~ "New Corp"
    end
  end

  describe "company creation" do
    test "creates company and redirects on success", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/companies/new")

      view
      |> form("form", %{company_name: "My New Company"})
      |> render_submit()

      # handle_info processes asynchronously — assert the redirect
      {path, flash} = assert_redirect(view)
      assert path =~ "/companies/switch/"
      assert flash["success"] =~ "My New Company"

      tenant_id = URI.parse(path).path |> String.split("/") |> List.last()
      tenant = Repo.with_tenant(tenant_id, fn -> Repo.get!(Tenant, tenant_id) end)
      assert tenant.name == "My New Company"
    end
  end
end
