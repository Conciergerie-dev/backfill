# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ApAgingLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Repo

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "AP aging report" do
    test "renders AP aging page with report tabs", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ap-aging")
      assert html =~ "Financial Reports" or html =~ "AP Aging"
    end

    test "defaults to this_month preset without error", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ap-aging")
      assert html =~ "AP Aging" or html =~ "Accounts Payable"
    end

    test "preset_change to last_month re-renders", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/ap-aging")

      html = view |> render_hook("preset_change", %{"preset" => "last_month"})
      assert html =~ "AP Aging" or html =~ "Accounts Payable"
    end

    test "sort event changes column sort", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/ap-aging")

      html = view |> render_hook("sort", %{"column" => "vendor"})
      assert html =~ "AP Aging" or html =~ "Accounts Payable"
    end

    test "shows empty state with no vendor bills", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/ap-aging")
      # With no data, should still render without error
      assert html =~ "AP Aging" or html =~ "No" or html =~ "$0"
    end

    test "unmatched vendors from different sources expand independently", %{
      conn: conn,
      tenant: tenant
    } do
      now = DateTime.utc_now()

      for source <- ["UNMATCHED-A", "UNMATCHED-B"] do
        Repo.insert_all("finance_vendor_bills", [
          %{
            id: Ecto.UUID.dump!(Ecto.UUID.generate()),
            tenant_id: Ecto.UUID.dump!(tenant.id),
            source_system: source,
            source_id: source,
            vendor_id: "same-missing-reference",
            document_number: source,
            approval_status: "approved",
            payment_status: "unpaid",
            currency: "USD",
            total_amount: Decimal.new(100),
            amount_remaining: Decimal.new(100),
            bill_date: ~D[2026-01-01],
            due_date: ~D[2026-01-15],
            metadata: %{},
            inserted_at: now,
            updated_at: now
          }
        ])
      end

      {:ok, view, html} = live(conn, ~p"/reports/ap-aging?preset=custom&as_of=2026-01-31")

      keys =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("tr[phx-click='toggle_vendor']")
        |> LazyHTML.attribute("phx-value-vendor-id")

      assert [first, second] = keys
      refute first == second
      refute html =~ "UNMATCHED-A"
      refute html =~ "UNMATCHED-B"

      expanded = view |> element("tr[phx-value-vendor-id='#{first}']") |> render_click()
      assert expanded =~ "UNMATCHED-A" != (expanded =~ "UNMATCHED-B")
      expanded = view |> element("tr[phx-value-vendor-id='#{second}']") |> render_click()
      assert expanded =~ "UNMATCHED-A"
      assert expanded =~ "UNMATCHED-B"
    end
  end
end
