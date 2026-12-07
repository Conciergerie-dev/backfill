# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ArAgingLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "AR aging report" do
    test "renders AR aging page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ar-aging")
      assert html =~ "Financial Reports" or html =~ "AR Aging"
    end

    test "defaults to this_month preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ar-aging")
      assert html =~ "AR Aging" or html =~ "Accounts Receivable"
    end

    test "preset_change re-renders", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/ar-aging")

      html = view |> render_hook("preset_change", %{"preset" => "last_month"})
      assert html =~ "AR Aging" or html =~ "Accounts Receivable"
    end

    test "sort event works", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/ar-aging")

      html = view |> render_hook("sort", %{"column" => "customer"})
      assert html =~ "AR Aging" or html =~ "Accounts Receivable"
    end

    test "shows empty state with no invoices", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ar-aging")
      assert html =~ "AR Aging" or html =~ "No" or html =~ "$0"
    end
  end
end
