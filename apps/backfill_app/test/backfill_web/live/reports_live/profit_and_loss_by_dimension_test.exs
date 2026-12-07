# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.ProfitAndLossByDimensionTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest

  alias BackfillWeb.ReportsLive.ProfitAndLossByDimension

  test "keeps no-code accounts distinct across dimension columns" do
    report = %{
      segments: [
        %{
          dimension_value: "Services",
          revenue: [
            %{
              account_id: "account-consulting",
              account_code: nil,
              account_name: "Consulting Revenue",
              amount: Decimal.new("100.00")
            },
            %{
              account_id: "account-support",
              account_code: nil,
              account_name: "Support Revenue",
              amount: Decimal.new("75.00")
            }
          ],
          expenses: [],
          total_revenue: Decimal.new("175.00"),
          total_expenses: Decimal.new("0.00"),
          net_income: Decimal.new("175.00")
        }
      ],
      totals: %{
        total_revenue: Decimal.new("175.00"),
        total_expenses: Decimal.new("0.00"),
        net_income: Decimal.new("175.00")
      }
    }

    assigns = %{report: report}

    html =
      rendered_to_string(~H"""
      <ProfitAndLossByDimension.columnar_report
        report={@report}
        company_name="Backfill"
        start_date={~D[2026-01-01]}
        end_date={~D[2026-01-31]}
        accounting_method={:accrual}
        dimension_key="class"
        page_title="Profit & Loss by Class"
      />
      """)

    assert html =~ "Consulting Revenue"
    assert html =~ "Support Revenue"
  end
end
