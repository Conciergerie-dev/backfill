# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.IncomeStatementByDimensionTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  import Backfill.TenantsFixtures
  alias Backfill.Ledger.Reports.{IncomeStatement, IncomeStatementByDimension}

  test "groups no-code accounts by account_id instead of account_code" do
    tenant =
      tenant_fixture(%{
        id: Ecto.UUID.generate(),
        name: "Income Statement By Dimension Test Tenant",
        slug: "is-by-dim-test-#{System.unique_integer([:positive])}"
      })

    cash =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "cash",
          name: "Cash",
          code: "1000",
          type: "asset",
          active: true
        },
        tenant: tenant.id
      )

    revenue_a =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "csv_upload",
          source_id: "revenue-a",
          name: "No Code Revenue",
          type: "revenue",
          active: true
        },
        tenant: tenant.id
      )

    revenue_b =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "csv_upload",
          source_id: "revenue-b",
          name: "No Code Revenue",
          type: "revenue",
          active: true
        },
        tenant: tenant.id
      )

    assert is_nil(revenue_a.code)
    assert is_nil(revenue_b.code)

    create_posted_entry(tenant.id, ~D[2026-01-10], [
      %{account_id: cash.id, debit_amount: Decimal.new("100.00")},
      %{
        account_id: revenue_a.id,
        credit_amount: Decimal.new("100.00"),
        dimensions: %{"class" => "retail"}
      }
    ])

    create_posted_entry(tenant.id, ~D[2026-01-11], [
      %{account_id: cash.id, debit_amount: Decimal.new("75.00")},
      %{
        account_id: revenue_b.id,
        credit_amount: Decimal.new("75.00"),
        dimensions: %{"class" => "retail"}
      }
    ])

    report =
      IncomeStatementByDimension.generate(
        tenant.id,
        ~D[2026-01-01],
        ~D[2026-01-31],
        "class"
      )

    retail = Enum.find(report.segments, &(&1.dimension_value == "retail"))

    assert Enum.map(retail.revenue, & &1.account_id) |> Enum.sort() ==
             [revenue_a.id, revenue_b.id] |> Enum.sort()

    assert Enum.find(retail.revenue, &(&1.account_id == revenue_a.id)).account_code == nil
    assert Enum.find(retail.revenue, &(&1.account_id == revenue_b.id)).account_code == nil
    assert Decimal.equal?(retail.total_revenue, Decimal.new("175.00"))
  end

  for dimension <- ["class", "location", "custom_segment"] do
    @dimension dimension
    test "#{dimension}: missing, blank and named segments conserve current and comparative totals" do
      tenant =
        tenant_fixture(%{
          id: Ecto.UUID.generate(),
          name: "Dimension conservation",
          slug: "dimension-#{System.unique_integer([:positive])}"
        })

      accounts =
        Map.new([cash: "asset", revenue: "revenue", expense: "expense"], fn {key, type} ->
          account =
            Ledger.create_canonical_account!(
              %{
                tenant_id: tenant.id,
                source_system: "manual",
                source_id: Atom.to_string(key),
                name: Atom.to_string(key),
                type: type,
                active: true
              },
              tenant: tenant.id
            )

          {key, account}
        end)

      for {date, value, amount} <- [
            {~D[2025-01-10], nil, "100"},
            {~D[2025-01-11], "", "50"},
            {~D[2025-01-12], "current", "25"},
            {~D[2024-01-10], "prior-only", "40"},
            {~D[2024-01-11], "", "10"}
          ] do
        dimensions = if is_nil(value), do: %{}, else: %{@dimension => value}

        create_posted_entry(tenant.id, date, [
          %{account_id: accounts.cash.id, debit_amount: Decimal.new(amount)},
          %{
            account_id: accounts.revenue.id,
            credit_amount: Decimal.new(amount),
            dimensions: dimensions
          }
        ])

        create_posted_entry(tenant.id, date, [
          %{
            account_id: accounts.expense.id,
            debit_amount: Decimal.new(5),
            dimensions: dimensions
          },
          %{account_id: accounts.cash.id, credit_amount: Decimal.new(5)}
        ])
      end

      report =
        IncomeStatementByDimension.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31], @dimension,
          comparative_start_date: ~D[2024-01-01],
          comparative_end_date: ~D[2024-01-31]
        )

      assert Enum.map(report.segments, & &1.dimension_value) == [
               "current",
               "prior-only",
               "Unallocated"
             ]

      consolidated = IncomeStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      prior = IncomeStatement.generate(tenant.id, ~D[2024-01-01], ~D[2024-01-31])

      for {field, current_total, prior_total} <- [
            {:total_revenue, consolidated.income.total, prior.income.total},
            {:total_expenses, consolidated.expenses.total, prior.expenses.total},
            {:net_income, consolidated.net_income, prior.net_income}
          ] do
        assert Decimal.eq?(Map.fetch!(report.totals, field), current_total)

        comparative =
          Enum.reduce(report.segments, Decimal.new(0), fn segment, sum ->
            Decimal.add(sum, Map.fetch!(segment.comparative, field))
          end)

        assert Decimal.eq?(comparative, prior_total)
      end

      unallocated = Enum.find(report.segments, &(&1.dimension_value == "Unallocated"))
      assert Decimal.eq?(unallocated.total_revenue, Decimal.new(150))
      prior_only = Enum.find(report.segments, &(&1.dimension_value == "prior-only"))
      assert Decimal.eq?(prior_only.total_revenue, Decimal.new(0))
      assert Decimal.eq?(prior_only.comparative.total_revenue, Decimal.new(40))

      empty_current =
        IncomeStatementByDimension.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31], @dimension,
          comparative_start_date: ~D[2024-01-01],
          comparative_end_date: ~D[2024-01-31]
        )

      assert Enum.map(empty_current.segments, & &1.dimension_value) == [
               "prior-only",
               "Unallocated"
             ]

      assert Decimal.eq?(empty_current.totals.total_revenue, Decimal.new(0))

      assert Decimal.eq?(
               Enum.reduce(
                 empty_current.segments,
                 Decimal.new(0),
                 &Decimal.add(&1.comparative.total_revenue, &2)
               ),
               Decimal.new(50)
             )
    end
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
