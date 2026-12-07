# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.CashFlowTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    cash =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cash",
          code: "1000",
          name: "Cash",
          type: "asset",
          sub_type: "bank",
          slot: "cash",
          active: true
        },
        tenant: tenant.id
      )

    revenue =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "revenue",
          code: "4000",
          name: "Service Revenue",
          type: "revenue",
          sub_type: "income",
          active: true
        },
        tenant: tenant.id
      )

    expense =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "expense",
          code: "5000",
          name: "Operating Expense",
          type: "expense",
          sub_type: "expense",
          active: true
        },
        tenant: tenant.id
      )

    %{cash: cash, revenue: revenue, expense: expense}
  end

  describe "cash-flow report" do
    test "renders cash-flow statement with default date range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      assert has_element?(view, "#cash-flow-report")
      assert has_element?(view, "#cash-flow-reconciled-badge")
      assert has_element?(view, "#cash-flow-export-csv")
      assert has_element?(view, "#cash-flow-export-pdf")
      html = render(view)
      assert html =~ "lg:absolute lg:right-6 lg:top-4"
      assert html =~ "whitespace-nowrap"
    end

    test "preset_change event switches preset", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      render_click(view, "preset_change", %{"preset" => "this_quarter"})
      assert_patch(view)
    end

    test "legacy cash method requests explicitly show accrual reports", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      render_click(view, "method_change", %{"method" => "cash"})
      assert_patch(view)
      assert render(view) =~ "Cash-basis reports are unavailable. Showing accrual basis."
      assert render(view) =~ "Accrual Basis"
      refute render(view) =~ "Cash Basis"
      refute has_element?(view, "button[phx-value-method=cash]")
    end

    test "legacy cash links show an explicit accrual fallback", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow?method=cash")

      assert render(view) =~ "Cash-basis reports are unavailable. Showing accrual basis."
      assert render(view) =~ "Accrual Basis"
      refute render(view) =~ "Cash Basis"
    end

    test "date range picker callback patches custom dates", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      send(
        view.pid,
        {"report_date_changed", %{"start_date" => "2025-01-01", "end_date" => "2025-01-31"}}
      )

      assert_patch(view)
    end

    test "toggle_section event collapses section", %{
      conn: conn,
      tenant: tenant,
      cash: cash,
      revenue: revenue
    } do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        debit(cash, "1000.00"),
        credit(revenue, "1000.00")
      ])

      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      html = render_click(view, "toggle_section", %{"section" => "operating"})
      assert html =~ "Financial Reports"
    end

    test "export events with report loaded", %{
      conn: conn,
      tenant: tenant,
      cash: cash,
      revenue: revenue,
      expense: expense
    } do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        debit(cash, "1000.00"),
        credit(revenue, "1000.00")
      ])

      create_posted_entry(tenant.id, ~D[2025-01-20], [
        debit(expense, "250.00"),
        credit(cash, "250.00")
      ])

      {:ok, view, _html} = live(conn, ~p"/reports/cash-flow")

      assert render_click(view, "export_cash_flow_csv", %{}) =~ "Financial Reports"
      assert render_click(view, "export_cash_flow_pdf", %{}) =~ "Financial Reports"
    end
  end

  test "ambiguous activity clears a previous report and blocks stale exports until the range changes",
       c do
    equipment =
      Ledger.create_canonical_account!(
        %{
          tenant_id: c.tenant.id,
          source_system: "manual",
          source_id: "equipment",
          name: "Equipment",
          type: "asset",
          sub_type: "fixed",
          active: true
        },
        tenant: c.tenant.id
      )

    loan =
      Ledger.create_canonical_account!(
        %{
          tenant_id: c.tenant.id,
          source_system: "manual",
          source_id: "loan",
          name: "Loan",
          type: "liability",
          sub_type: "long_term",
          active: true
        },
        tenant: c.tenant.id
      )

    entry =
      create_posted_entry(c.tenant.id, ~D[2025-01-15], [
        debit(equipment, "100"),
        credit(loan, "70"),
        credit(c.cash, "30")
      ])

    {:ok, view, _} =
      live(c.conn, ~p"/reports/cash-flow?start=2024-01-01&end=2024-01-31&preset=custom")

    assert has_element?(view, "#cash-flow-report")

    send(
      view.pid,
      {"report_date_changed", %{"start_date" => "2025-01-01", "end_date" => "2025-01-31"}}
    )

    assert_patch(view)
    assert has_element?(view, "#cash-flow-classification-error")
    assert render(view) =~ entry.id
    refute has_element?(view, "#cash-flow-report")
    refute has_element?(view, "#cash-flow-export-csv")
    refute has_element?(view, "#cash-flow-export-pdf")

    for event <- ["export_cash_flow_csv", "export_cash_flow_pdf"] do
      render_click(view, event, %{})
      refute_push_event(view, "download_url", _)
    end

    send(
      view.pid,
      {"report_date_changed", %{"start_date" => "2024-01-01", "end_date" => "2024-01-31"}}
    )

    assert_patch(view)
    assert has_element?(view, "#cash-flow-report")
    refute has_element?(view, "#cash-flow-classification-error")
  end

  defp debit(account, amount) do
    %{account_id: account.id, debit_amount: Decimal.new(amount)}
  end

  defp credit(account, amount) do
    %{account_id: account.id, credit_amount: Decimal.new(amount)}
  end

  defp create_posted_entry(tenant_id, entry_date, lines) do
    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant_id,
        entry_date: entry_date,
        status: :posted,
        lines:
          lines
          |> Enum.with_index(1)
          |> Enum.map(fn {line, idx} ->
            line
            |> Map.put(:tenant_id, tenant_id)
            |> Map.put(:line_number, idx)
          end)
      },
      tenant: tenant_id
    )
  end
end
