# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.BalanceSheetTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.BalanceSheet
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  describe "generate/3" do
    setup do
      tenant =
        TenantsFixtures.tenant_fixture(%{
          id: Ecto.UUID.generate(),
          name: "Balance Sheet Test Tenant",
          slug: "bs-test-#{System.unique_integer([:positive])}"
        })

      # Create accounts of each type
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
            active: true
          },
          tenant: tenant.id
        )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "ar",
          code: "1100",
          name: "Accounts Receivable",
          type: "asset",
          sub_type: "accounts_receivable",
          active: true
        },
        tenant: tenant.id
      )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "ap",
          code: "2000",
          name: "Accounts Payable",
          type: "liability",
          sub_type: "accounts_payable",
          active: true
        },
        tenant: tenant.id
      )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "re",
          code: "3000",
          name: "Retained Earnings",
          type: "equity",
          sub_type: "retained_earnings",
          active: true
        },
        tenant: tenant.id
      )

      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "stock",
          code: "3100",
          name: "Common Stock",
          type: "equity",
          sub_type: "owner_equity",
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
            name: "Office Expenses",
            type: "expense",
            sub_type: "expense",
            active: true
          },
          tenant: tenant.id
        )

      # Non-cash asset for depreciation tests
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "accum_dep",
          code: "1500",
          name: "Accumulated Depreciation",
          type: "asset",
          sub_type: "fixed",
          active: true
        },
        tenant: tenant.id
      )

      %{tenant: tenant, cash: cash, revenue: revenue, expense: expense}
    end

    test "returns empty balance sheet with zero totals when no entries", %{tenant: tenant} do
      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      assert report.tenant_id == tenant.id
      assert report.as_of_date == ~D[2025-12-31]
      assert report.assets == []
      assert report.liabilities == []
      assert report.equity == []
      assert Decimal.equal?(report.total_assets, Decimal.new(0))
      assert Decimal.equal?(report.total_liabilities, Decimal.new(0))
      assert Decimal.equal?(report.total_equity, Decimal.new(0))
      assert report.balanced? == true
      assert report.accounting_method == :accrual
    end

    test "calculates asset balances correctly (debit - credit)", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("1000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("1000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-20],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "2000",
              debit_amount: Decimal.new("200.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "1000",
              credit_amount: Decimal.new("200.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      cash = Enum.find(report.assets, &(&1.account_code == "1000"))
      assert Decimal.equal?(cash.balance, Decimal.new("800.00"))
    end

    test "calculates liability balances correctly (credit - debit)", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("500.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "2000",
              credit_amount: Decimal.new("500.00")
            }
          ]
        },
        tenant: tenant.id
      )

      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-20],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "2000",
              debit_amount: Decimal.new("100.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "1000",
              credit_amount: Decimal.new("100.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      ap = Enum.find(report.liabilities, &(&1.account_code == "2000"))
      assert Decimal.equal?(ap.balance, Decimal.new("400.00"))
    end

    test "calculates equity balances correctly (credit - debit)", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("10000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3100",
              credit_amount: Decimal.new("10000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      stock = Enum.find(report.equity, &(&1.account_code == "3100"))
      assert Decimal.equal?(stock.balance, Decimal.new("10000.00"))
    end

    test "balanced sheet passes accounting equation check", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("10000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3100",
              credit_amount: Decimal.new("10000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("5000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "2000",
              credit_amount: Decimal.new("5000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31])

      assert report.balanced? == true
      assert Decimal.equal?(report.total_assets, Decimal.new("15000.00"))
      assert Decimal.equal?(report.total_liabilities, Decimal.new("5000.00"))
      assert Decimal.equal?(report.total_equity, Decimal.new("10000.00"))
    end

    test "excludes draft entries", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("1000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("1000.00")
            }
          ]
        },
        tenant: tenant.id
      )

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
              debit_amount: Decimal.new("9999.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("9999.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31])
      assert Decimal.equal?(report.total_assets, Decimal.new("1000.00"))
    end

    test "respects as_of_date cutoff", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("1000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("1000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-06-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("5000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("5000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-01-31])
      assert Decimal.equal?(report.total_assets, Decimal.new("1000.00"))

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31])
      assert Decimal.equal?(report.total_assets, Decimal.new("6000.00"))
    end

    test "raises when unbalanced and assert_balanced? is true", %{tenant: tenant, cash: cash} do
      now = DateTime.utc_now()

      TenantRecords.insert!(tenant.id, %Backfill.Resources.Finance.JournalEntry{
        id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        entry_date: ~D[2025-01-15],
        status: :posted,
        currency: "USD",
        functional_currency: "USD",
        primary_transaction_currency: "USD",
        currency_schema_version: 1,
        currency_conversion_status: :not_required,
        inserted_at: now,
        updated_at: now,
        lines: [
          %Backfill.Resources.Finance.JournalEntryLine{
            id: Ecto.UUID.generate(),
            tenant_id: tenant.id,
            line_number: 1,
            account_id: cash.id,
            account_code: "1000",
            debit_amount: Decimal.new("100.00"),
            transaction_currency: "USD",
            transaction_debit_amount: Decimal.new("100.00"),
            functional_currency: "USD",
            functional_debit_amount: Decimal.new("100.00"),
            inserted_at: now,
            updated_at: now
          }
        ]
      })

      assert_raise ArgumentError, ~r/balance sheet is unbalanced/, fn ->
        BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: true)
      end
    end

    test "returns report without raising when assert_balanced? is false", %{
      tenant: tenant,
      cash: cash
    } do
      now = DateTime.utc_now()

      TenantRecords.insert!(tenant.id, %Backfill.Resources.Finance.JournalEntry{
        id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        entry_date: ~D[2025-01-15],
        status: :posted,
        currency: "USD",
        functional_currency: "USD",
        primary_transaction_currency: "USD",
        currency_schema_version: 1,
        currency_conversion_status: :not_required,
        inserted_at: now,
        updated_at: now,
        lines: [
          %Backfill.Resources.Finance.JournalEntryLine{
            id: Ecto.UUID.generate(),
            tenant_id: tenant.id,
            line_number: 1,
            account_id: cash.id,
            account_code: "1000",
            debit_amount: Decimal.new("100.00"),
            transaction_currency: "USD",
            transaction_debit_amount: Decimal.new("100.00"),
            functional_currency: "USD",
            functional_debit_amount: Decimal.new("100.00"),
            inserted_at: now,
            updated_at: now
          }
        ]
      })

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)
      assert report.balanced? == false
    end

    test "orders accounts by account code", %{tenant: tenant} do
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1100",
              debit_amount: Decimal.new("100.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "1000",
              debit_amount: Decimal.new("200.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 3,
              account_code: "3000",
              credit_amount: Decimal.new("300.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31])

      asset_codes = Enum.map(report.assets, & &1.account_code)
      assert asset_codes == Enum.sort(asset_codes)
    end

    test "groups accounts into sub-type sections", %{tenant: tenant} do
      # Cash (bank sub_type) + AR (accounts_receivable sub_type)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("5000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "1100",
              debit_amount: Decimal.new("3000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 3,
              account_code: "3100",
              credit_amount: Decimal.new("8000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31])

      assert Decimal.equal?(report.asset_sections.bank.total, Decimal.new("5000.00"))
      assert length(report.asset_sections.bank.rows) == 1

      assert Decimal.equal?(
               report.asset_sections.accounts_receivable.total,
               Decimal.new("3000.00")
             )

      assert Decimal.equal?(report.equity_sections.owner_equity.total, Decimal.new("8000.00"))
    end

    test "excludes reversed entries and reversal entries from balances", %{tenant: tenant} do
      # Posted entry: debit Cash 1000, credit Retained Earnings 1000
      original =
        Ledger.create_journal_entry!(
          %{
            tenant_id: tenant.id,
            entry_date: ~D[2025-01-15],
            status: :posted,
            lines: [
              %{
                tenant_id: tenant.id,
                line_number: 1,
                account_code: "1000",
                debit_amount: Decimal.new("1000.00")
              },
              %{
                tenant_id: tenant.id,
                line_number: 2,
                account_code: "3000",
                credit_amount: Decimal.new("1000.00")
              }
            ]
          },
          tenant: tenant.id
        )

      # Second posted entry that stays active
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-02-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("500.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              credit_amount: Decimal.new("500.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Reversal entry (swapped debits/credits, references original)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-03-01],
          status: :posted,
          reverses_entry_id: original.id,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              credit_amount: Decimal.new("1000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "3000",
              debit_amount: Decimal.new("1000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Mark original as reversed
      original
      |> Ash.Changeset.for_update(:mark_reversed, %{}, tenant: tenant.id)
      |> Ash.update!()

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      # The original and its dated reversal offset; only the second entry remains.
      assert Decimal.equal?(report.total_assets, Decimal.new("500.00"))
    end

    test "includes net income from revenue and expense accounts", %{tenant: tenant} do
      # Revenue: credit $5000 service revenue, debit $5000 cash
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-03-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("5000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("5000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Expense: debit $2000 expense, credit $2000 cash
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-03-15],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "5000",
              debit_amount: Decimal.new("2000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "1000",
              credit_amount: Decimal.new("2000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      # Net income = 5000 - 2000 = 3000
      assert Decimal.equal?(report.net_income, Decimal.new("3000.00"))
      # Assets = 5000 - 2000 = 3000 (cash)
      assert Decimal.equal?(report.total_assets, Decimal.new("3000.00"))
      # Equity = 0 (accounts) + 3000 (net income) = 3000
      assert Decimal.equal?(report.total_equity, Decimal.new("3000.00"))
      assert report.balanced? == true
    end

    test "splits net income into current fiscal year and prior retained earnings", %{
      tenant: tenant
    } do
      # 2024 revenue (prior fiscal year): debit cash, credit revenue
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2024-06-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("10000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("10000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # 2025 revenue (current fiscal year): debit cash, credit revenue
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-03-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("3000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("3000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      # Net income should be current fiscal year only (2025): $3000
      assert Decimal.equal?(report.net_income, Decimal.new("3000.00"))
      # Prior year earnings ($10000) folded into retained_earnings section
      assert Decimal.equal?(
               report.equity_sections.retained_earnings.total,
               Decimal.new("10000.00")
             )

      # Total equity = 0 (accounts) + 3000 (net income) + 10000 (prior) = 13000
      assert Decimal.equal?(report.total_equity, Decimal.new("13000.00"))
      assert report.balanced? == true
    end

    test "respects custom fiscal_year_start_month", %{tenant: tenant} do
      # Set fiscal year to start in April
      tenant
      |> Ash.Changeset.for_update(:update, %{fiscal_year_start_month: 4})
      |> Ash.update!()

      # Entry in March 2025 (prior fiscal year: Apr 2024 - Mar 2025)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-02-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("7000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("7000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Entry in June 2025 (current fiscal year: Apr 2025 - Mar 2026)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-06-01],
          status: :posted,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("2000.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("2000.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = BalanceSheet.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      # Current fiscal year (Apr-Dec 2025) net income = $2000
      assert Decimal.equal?(report.net_income, Decimal.new("2000.00"))
      # Prior earnings (before Apr 2025) = $7000
      assert Decimal.equal?(
               report.equity_sections.retained_earnings.total,
               Decimal.new("7000.00")
             )

      assert report.balanced? == true
    end

    test "rejects unsupported cash basis", %{tenant: tenant} do
      assert_raise ArgumentError, ~r/Only accrual-basis/, fn ->
        BalanceSheet.generate(tenant.id, ~D[2025-12-31], accounting_method: :cash)
      end
    end
  end
end
