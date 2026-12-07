# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ProfitAndLossByLocationTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    # Create minimal chart of accounts
    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "cash",
        code: "1000",
        name: "Cash",
        type: "asset",
        slot: "cash",
        active: true
      },
      tenant: tenant.id
    )

    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "revenue",
        code: "4000",
        name: "Sales Revenue",
        type: "revenue",
        active: true
      },
      tenant: tenant.id
    )

    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "expense",
        code: "5000",
        name: "Operating Expenses",
        type: "expense",
        active: true
      },
      tenant: tenant.id
    )

    :ok
  end

  describe "P&L by Location report" do
    test "renders page with default date range", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss-by-location")

      assert html =~ "Financial Reports"
      assert html =~ "Profit &amp; Loss by Location"
    end

    test "renders with empty ledger (no transactions)", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss-by-location")

      assert html =~ "Financial Reports"
    end

    test "preset_change event updates URL", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss-by-location")

      render_click(view, "preset_change", %{"preset" => "this_quarter"})
      assert_patch(view)
    end

    test "legacy cash method requests explicitly show accrual reports", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss-by-location")

      render_click(view, "method_change", %{"method" => "cash"})
      assert_patch(view)
      assert render(view) =~ "Cash-basis reports are unavailable. Showing accrual basis."
      assert render(view) =~ "Accrual Basis"
      refute render(view) =~ "Cash Basis"
      refute has_element?(view, "button[phx-value-method=cash]")
    end

    test "renders columns for location dimension data", %{conn: conn, tenant: tenant} do
      # Create a location
      {:ok, _loc} = Ledger.create_location(%{name: "Engineering"}, tenant: tenant.id)

      # Use today so the entry falls within default "This Month" range
      today = Date.utc_today()

      # Create a journal entry with the location dimension
      create_posted_entry(tenant, today, [
        %{
          account_code: "1000",
          debit_amount: Decimal.new("500.00"),
          dimensions: %{"location" => "Engineering"}
        },
        %{
          account_code: "4000",
          credit_amount: Decimal.new("500.00"),
          dimensions: %{"location" => "Engineering"}
        }
      ])

      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss-by-location")

      assert html =~ "Engineering"
    end
  end

  defp create_posted_entry(tenant, entry_date, lines) do
    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant.id,
        entry_date: entry_date,
        status: :posted,
        lines:
          lines
          |> Enum.with_index(1)
          |> Enum.map(fn {line, idx} ->
            Map.merge(line, %{tenant_id: tenant.id, line_number: idx})
          end)
      },
      tenant: tenant.id
    )
  end
end
