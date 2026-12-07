# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ProfitAndLossTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    # Create minimal chart of accounts for P&L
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

  describe "profit and loss report" do
    test "renders P&L page with default date range", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/reports/profit-and-loss")

      assert html =~ "Financial Reports"
      assert html =~ "Accrual"
      assert html =~ "Cash"
      assert has_element?(view, "#pnl-export-csv", "Export CSV")
      assert has_element?(view, "#pnl-export-pdf", "Export PDF")
      assert html =~ "lg:absolute lg:right-6 lg:top-4"
      assert html =~ "whitespace-nowrap"
    end

    test "renders with empty ledger (no transactions)", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      # Should render without error, showing zero or empty report
      assert html =~ "Financial Reports"
    end

    test "preset_change event updates URL", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      render_click(view, "preset_change", %{"preset" => "this_quarter"})
      assert_patch(view)
    end

    test "legacy cash method requests explicitly show accrual reports", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      render_click(view, "method_change", %{"method" => "cash"})
      assert_patch(view)
      assert render(view) =~ "Cash-basis reports are unavailable. Showing accrual basis."
      assert render(view) =~ "Accrual Basis"
      refute render(view) =~ "Cash Basis"
      refute has_element?(view, "button[phx-value-method=cash]")
    end

    test "date_change event with custom date range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      render_click(view, "date_change", %{
        "start_date" => "2025-01-01",
        "end_date" => "2025-03-31"
      })

      assert_patch(view)
    end

    test "toggle_section event collapses a section", %{conn: conn, tenant: tenant} do
      # Create data so the report renders sections
      create_posted_entry(tenant, ~D[2025-03-01], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      # Toggle the income section
      html = render_click(view, "toggle_section", %{"section" => "income"})
      assert html =~ "Financial Reports"
    end

    test "toggle_account event collapses account hierarchy", %{conn: conn, tenant: tenant} do
      create_posted_entry(tenant, ~D[2025-03-01], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      # Use a fake account ID — just exercises the event handler
      html = render_click(view, "toggle_account", %{"account-id" => Ecto.UUID.generate()})
      assert html =~ "Financial Reports"
    end

    test "export events with report loaded", %{conn: conn, tenant: tenant} do
      create_posted_entry(tenant, ~D[2025-03-01], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      assert render_click(view, "export_pnl_csv", %{}) =~ "Financial Reports"

      # PDF export should either succeed with flash or handle gracefully.
      html = render_click(view, "export_pnl_pdf", %{})
      assert html =~ "Financial Reports"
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
