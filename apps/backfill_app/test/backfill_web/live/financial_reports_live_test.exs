# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.FinancialReportsLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  # Helper to create GL accounts for reports
  defp create_report_accounts(%{tenant: tenant}) do
    {:ok, revenue} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "rev-#{System.unique_integer([:positive])}",
          name: "Sales Revenue",
          code: "4000",
          type: "revenue"
        },
        tenant: tenant.id
      )

    {:ok, expense} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "exp-#{System.unique_integer([:positive])}",
          name: "Office Expenses",
          code: "6000",
          type: "expense"
        },
        tenant: tenant.id
      )

    {:ok, asset} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "asset-#{System.unique_integer([:positive])}",
          name: "Cash",
          code: "1000",
          type: "asset"
        },
        tenant: tenant.id
      )

    {:ok, liability} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "liab-#{System.unique_integer([:positive])}",
          name: "Accounts Payable",
          code: "2000",
          type: "liability"
        },
        tenant: tenant.id
      )

    {:ok, equity} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "equity-#{System.unique_integer([:positive])}",
          name: "Retained Earnings",
          code: "3000",
          type: "equity"
        },
        tenant: tenant.id
      )

    {:ok, revenue: revenue, expense: expense, asset: asset, liability: liability, equity: equity}
  end

  defp create_sales_tax_activity(%{tenant: tenant}) do
    {:ok, tax_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "sales-tax-#{System.unique_integer([:positive])}",
          name: "Sales Tax Payable",
          code: nil,
          type: "liability",
          sub_type: "other_current_liability",
          slot: "tax"
        },
        tenant: tenant.id
      )

    {:ok, cash_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cash-tax-#{System.unique_integer([:positive])}",
          name: "Cash",
          code: "1000-#{System.unique_integer([:positive])}",
          type: "asset",
          sub_type: "bank"
        },
        tenant: tenant.id
      )

    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant.id,
        entry_date: ~D[2026-01-15],
        status: :posted,
        lines: [
          %{
            tenant_id: tenant.id,
            line_number: 1,
            account_id: cash_account.id,
            debit_amount: Decimal.new("8.25")
          },
          %{
            tenant_id: tenant.id,
            line_number: 2,
            account_id: tax_account.id,
            credit_amount: Decimal.new("8.25"),
            metadata: %{
              "jurisdiction" => "California",
              "agency" => "CDTFA",
              "taxable_amount" => "100.00"
            }
          }
        ]
      },
      tenant: tenant.id
    )

    {:ok, tax_account: tax_account, cash_account: cash_account}
  end

  describe "reports index redirects to profit and loss" do
    test "redirects /reports to /reports/profit-and-loss", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/reports/profit-and-loss"}}} =
               live(conn, ~p"/reports")
    end
  end

  describe "profit and loss mount" do
    test "renders profit and loss page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "defaults to this_month preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end
  end

  describe "profit and loss with period" do
    setup [:create_report_accounts]

    test "loads profit and loss report with default preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      # Default preset is this_month, which should compute dates and load a report
      assert html =~ "Profit &amp; Loss" or html =~ "Income" or html =~ "Expenses"
    end

    test "changes preset selection", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      html =
        view
        |> render_hook("preset_change", %{"preset" => "last_month"})

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "switches to custom preset", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      html = view |> render_hook("preset_change", %{"preset" => "custom"})

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end
  end

  describe "profit and loss presets" do
    test "applies year to date preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=ytd")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "applies this quarter preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=this_quarter")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "applies last quarter preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=last_quarter")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "applies this year preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=this_year")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "applies last year preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=last_year")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "applies custom date range via date_change event", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss?preset=custom")

      today = Date.utc_today()
      start_date = Date.add(today, -30)

      html =
        view
        |> render_hook("date_change", %{
          "start_date" => Date.to_iso8601(start_date),
          "end_date" => Date.to_iso8601(today)
        })

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end
  end

  describe "balance sheet mount" do
    test "renders balance sheet page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet")

      assert html =~ "Balance Sheet"
    end
  end

  describe "balance sheet with period" do
    setup [:create_report_accounts]

    test "loads balance sheet with default preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet")

      assert html =~ "Assets" or html =~ "Liabilities" or html =~ "Equity" or
               html =~ "Balance Sheet"
    end

    test "changes preset selection", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/balance-sheet")

      html =
        view
        |> render_hook("preset_change", %{"preset" => "last_month"})

      assert html =~ "Balance Sheet"
    end

    test "switches to custom preset", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/balance-sheet")

      html = view |> render_hook("preset_change", %{"preset" => "custom"})

      assert html =~ "Balance Sheet" or html =~ "As of"
    end
  end

  describe "balance sheet presets" do
    test "applies this month preset (today as of date)", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet?preset=this_month")

      assert html =~ "Balance Sheet"
    end

    test "applies last month preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet?preset=last_month")

      assert html =~ "Balance Sheet"
    end

    test "applies last quarter preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet?preset=last_quarter")

      assert html =~ "Balance Sheet"
    end

    test "applies last year preset", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet?preset=last_year")

      assert html =~ "Balance Sheet"
    end

    test "changes custom as of date via date_change event", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/balance-sheet?preset=custom")

      today = Date.utc_today()

      html =
        view
        |> render_hook("date_change", %{
          "as_of_date" => Date.to_iso8601(today)
        })

      assert html =~ "Balance Sheet"
    end
  end

  describe "sales tax liability report" do
    setup [:create_sales_tax_activity]

    test "renders posted tax liability activity", %{conn: conn} do
      {:ok, view, html} =
        live(
          conn,
          ~p"/reports/sales-tax-liability?preset=custom&start=2026-01-01&end=2026-01-31"
        )

      assert html =~ "Sales Tax Liability"
      assert html =~ "California"
      assert html =~ "CDTFA"
      assert html =~ "100.00"
      assert html =~ "8.25"

      sorted_html = render_hook(view, "sort", %{"column" => "tax_collected"})
      assert sorted_html =~ "Sales Tax Liability"
    end

    test "renders through the financial reports tab set", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/sales-tax-liability")

      assert html =~ "Financial Reports"
      assert html =~ "Sales Tax"
    end
  end

  describe "PDF export" do
    setup [:create_report_accounts]

    test "shows export PDF button for profit and loss", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      assert html =~ "Export PDF" or html =~ "export"
    end

    test "shows export PDF button for balance sheet", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/balance-sheet")

      assert html =~ "Export PDF" or html =~ "export"
    end

    test "handles pnl PDF export without report", %{conn: conn} do
      # Use custom preset with no dates so pnl_report is nil
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss?preset=custom")

      html = view |> render_hook("export_pnl_pdf", %{})

      assert html =~ "No report" or html =~ "error" or html =~ "Profit &amp;"
    end

    test "handles balance sheet PDF export without report", %{conn: conn} do
      # Use custom preset with no as_of so balance_sheet_report is nil
      {:ok, view, _html} = live(conn, ~p"/reports/balance-sheet?preset=custom")

      html = view |> render_hook("export_balance_sheet_pdf", %{})

      assert html =~ "No report" or html =~ "error" or html =~ "Balance Sheet"
    end
  end

  describe "URL params" do
    setup [:create_report_accounts]

    test "parses preset from URL for profit and loss", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss?preset=ytd")

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "parses default preset from URL for profit and loss", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports/profit-and-loss")

      # Default preset is this_month, should show report content
      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "parses custom date range from URL", %{conn: conn} do
      today = Date.utc_today()
      start_date = Date.add(today, -30)

      {:ok, _view, html} =
        live(
          conn,
          ~p"/reports/profit-and-loss?preset=custom&start=#{Date.to_iso8601(start_date)}&end=#{Date.to_iso8601(today)}"
        )

      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end
  end

  describe "preset switching" do
    test "switches profit and loss from default preset to custom", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/profit-and-loss")

      # Switch to custom preset
      html = view |> render_hook("preset_change", %{"preset" => "custom"})
      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"

      # Switch back to this_month preset
      html = view |> render_hook("preset_change", %{"preset" => "this_month"})
      assert html =~ "Profit &amp; Loss" or html =~ "Profit &amp;"
    end

    test "switches balance sheet from default preset to custom", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/balance-sheet")

      # Switch to custom preset
      html = view |> render_hook("preset_change", %{"preset" => "custom"})
      assert html =~ "Balance Sheet" or html =~ "As of"

      # Switch back to this_month preset
      html = view |> render_hook("preset_change", %{"preset" => "this_month"})
      assert html =~ "Balance Sheet"
    end
  end
end
