# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.TrialBalanceTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Queries.AccountBalance
  alias Backfill.Ledger.Reports.TrialBalance
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        id: Ecto.UUID.generate(),
        name: "Trial Balance Test Tenant",
        slug: "tb-test-#{System.unique_integer([:positive])}"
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
          active: true
        },
        tenant: tenant.id
      )

    ar =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "ar",
          name: "Accounts Receivable",
          code: "1200",
          type: "asset",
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
          name: "Sales Revenue",
          code: "4000",
          type: "revenue",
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
          name: "Operating Expenses",
          code: "5000",
          type: "expense",
          active: true
        },
        tenant: tenant.id
      )

    %{tenant: tenant, cash: cash, ar: ar, revenue: revenue, expense: expense}
  end

  describe "generate/3" do
    test "groups by account_code and computes balanced totals", %{tenant: tenant} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      assert report.balanced? == true
      assert Decimal.equal?(report.totals.debits, Decimal.new("100.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("100.00"))

      cash_row = Enum.find(report.rows, &(&1.account_code == "1000"))
      assert Decimal.equal?(cash_row.debit_total, Decimal.new("100.00"))
      assert Decimal.equal?(cash_row.credit_total, Decimal.new("0"))

      revenue_row = Enum.find(report.rows, &(&1.account_code == "4000"))
      assert Decimal.equal?(revenue_row.debit_total, Decimal.new("0"))
      assert Decimal.equal?(revenue_row.credit_total, Decimal.new("100.00"))
    end

    test "aggregates multiple entries for the same account", %{tenant: tenant} do
      # Entry 1: Cash sale
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "1000", debit_amount: Decimal.new("50.00")},
        %{account_code: "4000", credit_amount: Decimal.new("50.00")}
      ])

      # Entry 2: Another cash sale
      create_posted_entry(tenant.id, ~D[2025-01-20], [
        %{account_code: "1000", debit_amount: Decimal.new("75.00")},
        %{account_code: "4000", credit_amount: Decimal.new("75.00")}
      ])

      # Entry 3: Pay expense from cash
      create_posted_entry(tenant.id, ~D[2025-01-25], [
        %{account_code: "5000", debit_amount: Decimal.new("30.00")},
        %{account_code: "1000", credit_amount: Decimal.new("30.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      assert report.balanced? == true
      # Total debits: 50 + 75 + 30 = 155
      # Total credits: 50 + 75 + 30 = 155
      assert Decimal.equal?(report.totals.debits, Decimal.new("155.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("155.00"))

      # Cash: 50 + 75 debit, 30 credit
      cash_row = Enum.find(report.rows, &(&1.account_code == "1000"))
      assert Decimal.equal?(cash_row.debit_total, Decimal.new("125.00"))
      assert Decimal.equal?(cash_row.credit_total, Decimal.new("30.00"))
      # Net debit should be 95
      assert Decimal.equal?(cash_row.net_debit, Decimal.new("95.00"))
      assert Decimal.equal?(cash_row.net_credit, Decimal.new("0"))

      # Revenue: 125 credit total
      revenue_row = Enum.find(report.rows, &(&1.account_code == "4000"))
      assert Decimal.equal?(revenue_row.credit_total, Decimal.new("125.00"))
    end

    test "reconciles mixed transaction currencies to account balances across dates", %{
      tenant: tenant,
      cash: cash,
      revenue: revenue
    } do
      create_valued_entry(tenant.id, cash.id, revenue.id, ~D[2025-01-15], "EUR", "100", "110")

      create_valued_entry(
        tenant.id,
        cash.id,
        revenue.id,
        ~D[2025-02-15],
        "JPY",
        "1000",
        "6.50"
      )

      january_report = TrialBalance.generate(tenant.id, ~D[2025-01-31])
      january_cash = Enum.find(january_report.rows, &(&1.account_id == cash.id))
      january_balance = AccountBalance.balance_as_of(tenant.id, cash.id, ~D[2025-01-31])

      assert january_report.balanced?
      assert Decimal.equal?(january_cash.debit_total, "110")
      assert Decimal.equal?(january_cash.net_debit, january_balance.balance)

      february_report = TrialBalance.generate(tenant.id, ~D[2025-02-28])
      february_cash = Enum.find(february_report.rows, &(&1.account_id == cash.id))
      february_balance = AccountBalance.balance_as_of(tenant.id, cash.id, ~D[2025-02-28])

      assert february_report.balanced?
      assert Decimal.equal?(february_cash.debit_total, "116.50")
      assert Decimal.equal?(february_cash.net_debit, february_balance.balance)
    end

    test "groups by account_id when line account_code snapshots differ", %{
      tenant: tenant,
      cash: cash,
      revenue: revenue
    } do
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_id: cash.id, account_code: "CASH-OLD", debit_amount: Decimal.new("100.00")},
        %{
          account_id: revenue.id,
          account_code: "REV-OLD",
          credit_amount: Decimal.new("100.00")
        }
      ])

      create_posted_entry(tenant.id, ~D[2025-01-11], [
        %{account_id: cash.id, account_code: "CASH-NEW", debit_amount: Decimal.new("75.00")},
        %{
          account_id: revenue.id,
          account_code: "REV-NEW",
          credit_amount: Decimal.new("75.00")
        }
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      revenue_rows = Enum.filter(report.rows, &(&1.account_id == revenue.id))
      assert [revenue_row] = revenue_rows
      assert revenue_row.account_code == revenue.code
      assert Decimal.equal?(revenue_row.credit_total, Decimal.new("175.00"))
    end

    test "excludes draft entries", %{tenant: tenant} do
      # Posted entry
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Draft entry (should be excluded)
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

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      # Should only include posted entry, not draft
      assert Decimal.equal?(report.totals.debits, Decimal.new("100.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("100.00"))
    end

    test "includes posted, pending_reversal, and reversed GL entries", %{tenant: tenant} do
      # Posted entry
      create_posted_entry(tenant.id, ~D[2025-01-10], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Pending reversal entry (still active, should be included)
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-15],
          status: :pending_reversal,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("50.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("50.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Reversed originals stay in the immutable GL and are offset by a dated reversal.
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-20],
          status: :reversed,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              debit_amount: Decimal.new("25.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              credit_amount: Decimal.new("25.00")
            }
          ]
        },
        tenant: tenant.id
      )

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      assert Decimal.equal?(report.totals.debits, Decimal.new("175.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("175.00"))
    end

    test "includes reversal entries so they offset reversed originals", %{tenant: tenant} do
      # Active posted entry
      original =
        create_posted_entry(tenant.id, ~D[2025-01-10], [
          %{account_code: "1000", debit_amount: Decimal.new("200.00")},
          %{account_code: "4000", credit_amount: Decimal.new("200.00")}
        ])

      # Another active entry
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("300.00")},
        %{account_code: "4000", credit_amount: Decimal.new("300.00")}
      ])

      # Reversal entry is a posted GL entry on its own effective date.
      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2025-01-20],
          status: :posted,
          reverses_entry_id: original.id,
          lines: [
            %{
              tenant_id: tenant.id,
              line_number: 1,
              account_code: "1000",
              credit_amount: Decimal.new("200.00")
            },
            %{
              tenant_id: tenant.id,
              line_number: 2,
              account_code: "4000",
              debit_amount: Decimal.new("200.00")
            }
          ]
        },
        tenant: tenant.id
      )

      # Mark original as reversed
      original
      |> Ash.Changeset.for_update(:mark_reversed, %{}, tenant: tenant.id)
      |> Ash.update!()

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      # Gross debits and credits include the original and its reversal, while
      # their account balances offset one another.
      assert Decimal.equal?(report.totals.debits, Decimal.new("700.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("700.00"))
    end

    test "excludes entries after as_of_date", %{tenant: tenant} do
      # Entry before cutoff
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      # Entry on cutoff date (should be included)
      create_posted_entry(tenant.id, ~D[2025-01-31], [
        %{account_code: "1000", debit_amount: Decimal.new("50.00")},
        %{account_code: "4000", credit_amount: Decimal.new("50.00")}
      ])

      # Entry after cutoff (should be excluded)
      create_posted_entry(tenant.id, ~D[2025-02-01], [
        %{account_code: "1000", debit_amount: Decimal.new("999.00")},
        %{account_code: "4000", credit_amount: Decimal.new("999.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-01-31])

      # Should include entries on and before Jan 31, not Feb 1
      assert Decimal.equal?(report.totals.debits, Decimal.new("150.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("150.00"))
    end

    test "enriches rows with account name and type from CanonicalAccount", %{tenant: tenant} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "1000", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      cash_row = Enum.find(report.rows, &(&1.account_code == "1000"))
      assert cash_row.account_name == "Cash"
      assert cash_row.account_type == "asset"

      revenue_row = Enum.find(report.rows, &(&1.account_code == "4000"))
      assert revenue_row.account_name == "Sales Revenue"
      assert revenue_row.account_type == "revenue"
    end

    test "handles accounts created during test", %{tenant: tenant} do
      # Create an additional account to verify report includes dynamically created accounts
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "9999",
          code: "9999",
          name: "Test Account",
          type: "asset",
          active: true
        },
        tenant: tenant.id
      )

      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "9999", debit_amount: Decimal.new("100.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      test_row = Enum.find(report.rows, &(&1.account_code == "9999"))
      assert test_row.account_name == "Test Account"
      assert test_row.account_type == "asset"
    end

    test "returns rows ordered by account_code ascending", %{tenant: tenant} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        %{account_code: "5000", debit_amount: Decimal.new("30.00")},
        %{account_code: "1200", debit_amount: Decimal.new("70.00")},
        %{account_code: "4000", credit_amount: Decimal.new("100.00")}
      ])

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      account_codes = Enum.map(report.rows, & &1.account_code)
      assert account_codes == Enum.sort(account_codes)
    end

    test "raises when unbalanced and assert_balanced? is true", %{tenant: tenant, cash: cash} do
      # Create unbalanced entry by bypassing validations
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
          # Missing credit line - unbalanced!
        ]
      })

      assert_raise ArgumentError, ~r/trial balance is unbalanced/, fn ->
        TrialBalance.generate(tenant.id, ~D[2025-12-31], assert_balanced?: true)
      end
    end

    test "returns report without raising when assert_balanced? is false", %{
      tenant: tenant,
      cash: cash
    } do
      # Create unbalanced entry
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

      report = TrialBalance.generate(tenant.id, ~D[2025-12-31], assert_balanced?: false)

      assert report.balanced? == false
      assert Decimal.equal?(report.totals.debits, Decimal.new("100.00"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("0"))
    end

    test "returns empty report when no entries exist", %{tenant: tenant} do
      report = TrialBalance.generate(tenant.id, ~D[2025-12-31])

      assert report.rows == []
      assert report.balanced? == true
      assert Decimal.equal?(report.totals.debits, Decimal.new("0"))
      assert Decimal.equal?(report.totals.credits, Decimal.new("0"))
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

  defp create_valued_entry(
         tenant_id,
         debit_account_id,
         credit_account_id,
         entry_date,
         transaction_currency,
         transaction_amount,
         functional_amount
       ) do
    exchange_rate =
      Decimal.div(Decimal.new(functional_amount), Decimal.new(transaction_amount))

    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant_id,
        entry_date: entry_date,
        status: :posted,
        currency: transaction_currency,
        primary_transaction_currency: transaction_currency,
        functional_currency: "USD",
        currency_schema_version: 1,
        currency_conversion_status: :complete,
        lines: [
          %{
            tenant_id: tenant_id,
            line_number: 1,
            account_id: debit_account_id,
            debit_amount: Decimal.new(transaction_amount),
            transaction_currency: transaction_currency,
            transaction_debit_amount: Decimal.new(transaction_amount),
            functional_currency: "USD",
            functional_debit_amount: Decimal.new(functional_amount),
            exchange_rate: exchange_rate,
            exchange_rate_date: entry_date,
            exchange_rate_source: "test",
            valuation_basis: :current
          },
          %{
            tenant_id: tenant_id,
            line_number: 2,
            account_id: credit_account_id,
            credit_amount: Decimal.new(transaction_amount),
            transaction_currency: transaction_currency,
            transaction_credit_amount: Decimal.new(transaction_amount),
            functional_currency: "USD",
            functional_credit_amount: Decimal.new(functional_amount),
            exchange_rate: exchange_rate,
            exchange_rate_date: entry_date,
            exchange_rate_source: "test",
            valuation_basis: :current
          }
        ]
      },
      tenant: tenant_id
    )
  end
end
