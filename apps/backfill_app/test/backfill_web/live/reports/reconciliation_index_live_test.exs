# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ReconciliationIndexLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "reconciliation index" do
    test "renders page with report tabs", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/reconciliation")
      assert html =~ "Financial Reports"
    end

    test "shows empty state when no reconciliations", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/reconciliation")
      assert html =~ "No completed reconciliations yet"
      assert html =~ "text-center"
      assert html =~ "max-w-sm"
    end
  end
end
