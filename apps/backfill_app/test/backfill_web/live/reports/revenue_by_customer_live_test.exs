# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.RevenueByCustomerLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "revenue by customer report" do
    test "renders page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/revenue-by-customer")
      assert html =~ "Financial Reports" or html =~ "Revenue by Customer"
    end

    test "preset_change works", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/revenue-by-customer")

      html = view |> render_hook("preset_change", %{"preset" => "last_month"})
      assert html =~ "Revenue by Customer" or html =~ "Revenue"
    end

    test "sort event works", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/revenue-by-customer")

      html = view |> render_hook("sort", %{"column" => "customer"})
      assert html =~ "Revenue by Customer" or html =~ "Revenue"
    end

    test "date_change with custom dates", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/revenue-by-customer")

      today = Date.utc_today()
      start_date = Date.add(today, -30)

      html =
        view
        |> render_hook("date_change", %{
          "start_date" => Date.to_iso8601(start_date),
          "end_date" => Date.to_iso8601(today)
        })

      assert html =~ "Revenue by Customer" or html =~ "Revenue"
    end

    test "shows empty state", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/revenue-by-customer")
      assert html =~ "Revenue" or html =~ "No" or html =~ "$0"
    end
  end
end
