# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.IncomeStatementTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.IncomeStatement
  alias Backfill.TenantsFixtures

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        id: Ecto.UUID.generate(),
        name: "Income Statement Test Tenant",
        slug: "is-test-#{System.unique_integer([:positive])}"
      })

    # Create chart of accounts
    cash =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cash",
          name: "Cash",
          code: "1000",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id
      )

    sales_revenue =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "sales",
          name: "Sales Revenue",
          code: "4000",
          type: "revenue",
          active: true
        },
        tenant: tenant.id
      )

    _service_revenue =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "service",
          name: "Service Revenue",
          code: "4100",
          type: "revenue",
          active: true
        },
        tenant: tenant.id
      )

    _rent_expense =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "rent",
          name: "Rent Expense",
          code: "5000",
          type: "expense",
          active: true
        },
        tenant: tenant.id
      )

    _salary_expense =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "salary",
          name: "Salary Expense",
          code: "5100",
          type: "expense",
          active: true
        },
        tenant: tenant.id
      )

    %{tenant: tenant, cash: cash, sales_revenue: sales_revenue}
  end

  test "an invoice collected next month cannot be presented as cash-basis income", %{
    tenant: tenant,
    cash: cash,
    sales_revenue: revenue
  } do
    receivable =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "receivable",
          name: "Accounts Receivable",
          type: "asset",
          sub_type: "accounts_receivable"
        },
        tenant: tenant.id
      )

    create_posted_entry(tenant.id, ~D[2026-01-15], [
      %{account_id: receivable.id, debit_amount: Decimal.new("100")},
      %{account_id: revenue.id, credit_amount: Decimal.new("100")}
    ])

    create_posted_entry(tenant.id, ~D[2026-02-15], [
      %{account_id: cash.id, debit_amount: Decimal.new("100")},
      %{account_id: receivable.id, credit_amount: Decimal.new("100")}
    ])

    january = IncomeStatement.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])
    february = IncomeStatement.generate(tenant.id, ~D[2026-02-01], ~D[2026-02-28])
    assert Decimal.equal?(january.net_income, Decimal.new("100"))
    assert Decimal.equal?(february.net_income, Decimal.new("0"))

    for {first, last} <- [{~D[2026-01-01], ~D[2026-01-31]}, {~D[2026-02-01], ~D[2026-02-28]}] do
      assert_raise ArgumentError, ~r/Only accrual-basis/, fn ->
        IncomeStatement.generate(tenant.id, first, last, accounting_method: :cash)
      end
    end
  end

  describe "generate/4 - five-section structure" do
    test "calculates income, expenses, and net income", %{tenant: tenant} do
      # Revenue entry: $1000 sales
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("1000.00")},
        %{account_code: "4000", credit_amount: Decimal.new("1000.00")}
      ])

      # Expense entry: $300 rent
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "5000", debit_amount: Decimal.new("300.00")},
        %{account_code: "1000", credit_amount: Decimal.new("300.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.income.total, Decimal.new("1000.00"))
      assert Decimal.equal?(report.expenses.total, Decimal.new("300.00"))
      assert Decimal.equal?(report.net_income, Decimal.new("700.00"))
      assert report.accounting_method == :accrual
    end

    test "aggregates multiple revenue and expense accounts", %{tenant: tenant} do
      # Sales revenue: $500
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      # Service revenue: $300
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("300.00")},
        %{account_code: "4100", credit_amount: Decimal.new("300.00")}
      ])

      # Rent expense: $200
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "5000", debit_amount: Decimal.new("200.00")},
        %{account_code: "1000", credit_amount: Decimal.new("200.00")}
      ])

      # Salary expense: $150
      create_posted_entry(tenant.id, ~D[2025-01-25], [
        %{account_code: "5100", debit_amount: Decimal.new("150.00")},
        %{account_code: "1000", credit_amount: Decimal.new("150.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      # Income: 500 + 300 = 800
      assert Decimal.equal?(report.income.total, Decimal.new("800.00"))
      assert length(report.income.rows) == 2

      # Expenses: 200 + 150 = 350
      assert Decimal.equal?(report.expenses.total, Decimal.new("350.00"))
      assert length(report.expenses.rows) == 2

      # Net income: 800 - 350 = 450
      assert Decimal.equal?(report.net_income, Decimal.new("450.00"))
    end

    test "only includes entries within date range", %{tenant: tenant} do
      # Entry before period (excluded)
      create_posted_entry(tenant.id, ~D[2024-12-31], [
        %{account_code: "1000", debit_amount: Decimal.new("999.00")},
        %{account_code: "4000", credit_amount: Decimal.new("999.00")}
      ])

      # Entry in period (included)
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Entry on end date (included)
      create_posted_entry(tenant.id, ~D[2025-01-31], [
        %{account_code: "1000", debit_amount: Decimal.new("50.00")},
        %{account_code: "4000", credit_amount: Decimal.new("50.00")}
      ])

      # Entry after period (excluded)
      create_posted_entry(tenant.id, ~D[2025-02-01], [
        %{account_code: "1000", debit_amount: Decimal.new("888.00")},
        %{account_code: "4000", credit_amount: Decimal.new("888.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      # Only Jan entries: 100 + 50 = 150
      assert Decimal.equal?(report.income.total, Decimal.new("150.00"))
    end

    test "excludes draft entries", %{tenant: tenant} do
      # Posted entry
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Draft entry (excluded)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-20],
          status: :draft,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("999.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("999.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.income.total, Decimal.new("100.00"))
    end

    test "enriches rows with account name", %{tenant: tenant} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "5000", debit_amount: Decimal.new("50.00")},
        %{account_code: "1000", credit_amount: Decimal.new("50.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      revenue_row = Enum.find(report.income.rows, &(&1.account_code == "4000"))
      assert revenue_row.account_name == "Sales Revenue"

      expense_row = Enum.find(report.expenses.rows, &(&1.account_code == "5000"))
      assert expense_row.account_name == "Rent Expense"
    end

    test "returns rows ordered by account_code", %{tenant: tenant} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("200.00")},
        %{account_code: "4100", credit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      revenue_codes = Enum.map(report.income.rows, & &1.account_code)
      assert revenue_codes == Enum.sort(revenue_codes)
    end

    test "handles net loss (expenses > revenue)", %{tenant: tenant} do
      # Small revenue
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Large expense
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "5000", debit_amount: Decimal.new("500.00")},
        %{account_code: "1000", credit_amount: Decimal.new("500.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.income.total, Decimal.new("100.00"))
      assert Decimal.equal?(report.expenses.total, Decimal.new("500.00"))
      # Net loss: 100 - 500 = -400
      assert Decimal.equal?(report.net_income, Decimal.new("-400.00"))
    end

    test "returns empty report when no revenue/expense entries", %{tenant: tenant} do
      # Only asset entries, no revenue/expense
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "1000", credit_amount: Decimal.new("100.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert report.income.rows == []
      assert report.expenses.rows == []
      assert Decimal.equal?(report.income.total, Decimal.new("0"))
      assert Decimal.equal?(report.expenses.total, Decimal.new("0"))
      assert Decimal.equal?(report.net_income, Decimal.new("0"))
    end

    test "handles revenue refunds (debit to revenue account)", %{tenant: tenant} do
      # Initial sale
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      # Refund (debit to revenue reduces it)
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "4000", debit_amount: Decimal.new("100.00")},
        %{account_code: "1000", credit_amount: Decimal.new("100.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      # Net revenue: 500 credit - 100 debit = 400
      assert Decimal.equal?(report.income.total, Decimal.new("400.00"))
    end
  end

  describe "sub-type grouping" do
    test "COGS accounts appear in cogs section", %{tenant: tenant} do
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cogs1",
          name: "Cost of Goods Sold",
          code: "5500",
          type: "expense",
          sub_type: "cogs",
          active: true
        },
        tenant: tenant.id
      )

      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5500", debit_amount: Decimal.new("200.00")},
        %{account_code: "1000", credit_amount: Decimal.new("200.00")}
      ])

      # Also create income to test gross profit
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "1000", debit_amount: Decimal.new("1000.00")},
        %{account_code: "4000", credit_amount: Decimal.new("1000.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert length(report.cogs.rows) == 1
      assert Decimal.equal?(report.cogs.total, Decimal.new("200.00"))
      # Gross profit: 1000 - 200 = 800
      assert Decimal.equal?(report.gross_profit, Decimal.new("800.00"))
      # COGS should NOT appear in regular expenses
      assert Enum.all?(report.expenses.rows, fn r -> r.account_code != "5500" end)
    end

    test "other_income accounts appear in other_income section", %{tenant: tenant} do
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "interest",
          name: "Interest Income",
          code: "4500",
          type: "revenue",
          sub_type: "other_income",
          active: true
        },
        tenant: tenant.id
      )

      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("50.00")},
        %{account_code: "4500", credit_amount: Decimal.new("50.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.other_income.total, Decimal.new("50.00"))
      # Should NOT appear in regular income
      assert Enum.all?(report.income.rows, fn r -> r.account_code != "4500" end)
    end

    test "other_expense accounts appear in other_expenses section", %{tenant: tenant} do
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "penalty",
          name: "Penalties",
          code: "5800",
          type: "expense",
          sub_type: "other_expense",
          active: true
        },
        tenant: tenant.id
      )

      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5800", debit_amount: Decimal.new("75.00")},
        %{account_code: "1000", credit_amount: Decimal.new("75.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.other_expenses.total, Decimal.new("75.00"))
      assert Enum.all?(report.expenses.rows, fn r -> r.account_code != "5800" end)
    end

    test "nil sub_type revenue falls into income section", %{tenant: tenant} do
      # Sales Revenue (code 4000) was created without sub_type in setup
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("500.00")},
        %{account_code: "4000", credit_amount: Decimal.new("500.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.income.total, Decimal.new("500.00"))
      assert Decimal.equal?(report.other_income.total, Decimal.new("0"))
    end

    test "nil sub_type expense falls into expenses section", %{tenant: tenant} do
      # Rent Expense (code 5000) was created without sub_type in setup
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5000", debit_amount: Decimal.new("300.00")},
        %{account_code: "1000", credit_amount: Decimal.new("300.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.expenses.total, Decimal.new("300.00"))
      assert Decimal.equal?(report.cogs.total, Decimal.new("0"))
      assert Decimal.equal?(report.other_expenses.total, Decimal.new("0"))
    end

    test "computed subtotals are correct", %{tenant: tenant} do
      # Create COGS and other accounts
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cogs2",
          name: "COGS",
          code: "5500",
          type: "expense",
          sub_type: "cogs",
          active: true
        },
        tenant: tenant.id
      )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "other_rev",
          name: "Other Revenue",
          code: "4500",
          type: "revenue",
          sub_type: "other_income",
          active: true
        },
        tenant: tenant.id
      )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "other_exp",
          name: "Other Expense",
          code: "5800",
          type: "expense",
          sub_type: "other_expense",
          active: true
        },
        tenant: tenant.id
      )

      # Income: 1000
      create_posted_entry(tenant.id, ~D[2025-01-05], [
        %{account_code: "1000", debit_amount: Decimal.new("1000.00")},
        %{account_code: "4000", credit_amount: Decimal.new("1000.00")}
      ])

      # COGS: 200
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "5500", debit_amount: Decimal.new("200.00")},
        %{account_code: "1000", credit_amount: Decimal.new("200.00")}
      ])

      # Operating expenses: 300
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5000", debit_amount: Decimal.new("300.00")},
        %{account_code: "1000", credit_amount: Decimal.new("300.00")}
      ])

      # Other income: 50
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "1000", debit_amount: Decimal.new("50.00")},
        %{account_code: "4500", credit_amount: Decimal.new("50.00")}
      ])

      # Other expense: 25
      create_posted_entry(tenant.id, ~D[2025-01-25], [
        %{account_code: "5800", debit_amount: Decimal.new("25.00")},
        %{account_code: "1000", credit_amount: Decimal.new("25.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      # Gross Profit = Income - COGS = 1000 - 200 = 800
      assert Decimal.equal?(report.gross_profit, Decimal.new("800.00"))
      # Net Operating Income = Gross Profit - Expenses = 800 - 300 = 500
      assert Decimal.equal?(report.net_operating_income, Decimal.new("500.00"))
      # Net Other Income = Other Income - Other Expenses = 50 - 25 = 25
      assert Decimal.equal?(report.net_other_income, Decimal.new("25.00"))
      # Net Income = Net Operating + Net Other = 500 + 25 = 525
      assert Decimal.equal?(report.net_income, Decimal.new("525.00"))
    end
  end

  describe "hierarchy" do
    test "child accounts nest under parent in rows", %{tenant: tenant} do
      # Create parent travel expense
      travel =
        Ledger.create_canonical_account!(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "travel",
            name: "Travel",
            code: "5200",
            type: "expense",
            active: true
          },
          tenant: tenant.id
        )

      # Create child airfare
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "airfare",
          name: "Travel:Airfare",
          code: "5201",
          type: "expense",
          parent_account_id: travel.id,
          active: true
        },
        tenant: tenant.id
      )

      # Post to parent
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "5200", debit_amount: Decimal.new("100.00")},
        %{account_code: "1000", credit_amount: Decimal.new("100.00")}
      ])

      # Post to child
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5201", debit_amount: Decimal.new("250.00")},
        %{account_code: "1000", credit_amount: Decimal.new("250.00")}
      ])

      report = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      travel_row = Enum.find(report.expenses.rows, &(&1.account_code == "5200"))
      assert travel_row != nil
      assert length(travel_row.children) == 1
      child = hd(travel_row.children)
      assert child.account_code == "5201"
      assert child.display_name == "Airfare"
    end
  end

  # Helper to create a posted journal entry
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
            Map.merge(line, %{tenant_id: tenant_id, line_number: idx})
          end)
      },
      tenant: tenant_id
    )
  end
end
