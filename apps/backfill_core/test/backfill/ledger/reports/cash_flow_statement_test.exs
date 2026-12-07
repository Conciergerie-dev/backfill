# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CashFlowStatementTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Ledger
  alias Backfill.Domains.Platform
  alias Backfill.Ledger.Reports.{CashFlowClassificationError, CashFlowStatement}
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{JournalEntry, JournalEntryLine}
  alias Backfill.TenantsFixtures

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        id: Ecto.UUID.generate(),
        name: "Cash Flow Test Tenant",
        slug: "cash-flow-test-#{System.unique_integer([:positive])}"
      })

    accounts = create_accounts(tenant.id)

    %{tenant: tenant, accounts: accounts}
  end

  describe "generate/4" do
    test "builds an indirect-method statement that reconciles to cash", %{
      tenant: tenant,
      accounts: accounts
    } do
      seed_worked_example(tenant.id, accounts)

      report = CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert report.reconciled?
      assert Decimal.equal?(report.net_income, Decimal.new("10000.00"))
      assert Decimal.equal?(report.operating.total, Decimal.new("9500.00"))
      assert Decimal.equal?(report.investing.total, Decimal.new("-8000.00"))
      assert Decimal.equal?(report.financing.total, Decimal.new("2000.00"))
      assert Decimal.equal?(report.net_change_in_cash, Decimal.new("3500.00"))
      assert Decimal.equal?(report.beginning_cash, Decimal.new("0"))
      assert Decimal.equal?(report.ending_cash, Decimal.new("3500.00"))
      assert Decimal.equal?(report.reconciliation_difference, Decimal.new("0.00"))

      ar_row = find_row(report.operating.working_capital, accounts.ar.id)
      ap_row = find_row(report.operating.working_capital, accounts.ap.id)

      depreciation_row =
        find_row(report.operating.adjustments, accounts.accumulated_depreciation.id)

      equipment_row = find_row(report.investing.rows, accounts.equipment.id)
      loan_row = find_row(report.financing.rows, accounts.loan.id)
      draw_row = find_row(report.financing.rows, accounts.owner_draw.id)

      assert Decimal.equal?(ar_row.amount, Decimal.new("-4000.00"))
      assert Decimal.equal?(ap_row.amount, Decimal.new("1500.00"))
      assert Decimal.equal?(depreciation_row.amount, Decimal.new("2000.00"))
      assert Decimal.equal?(equipment_row.amount, Decimal.new("-8000.00"))
      assert Decimal.equal?(loan_row.amount, Decimal.new("5000.00"))
      assert Decimal.equal?(draw_row.amount, Decimal.new("-3000.00"))

      refute Enum.any?(
               report.investing.rows,
               &(&1.account_id == accounts.accumulated_depreciation.id)
             )

      assert Enum.all?(
               report.operating.rows ++ report.investing.rows ++ report.financing.rows,
               & &1.account_id
             )
    end

    test "does not rely on account_code when accounts have no code", %{
      tenant: tenant,
      accounts: accounts
    } do
      seed_worked_example(tenant.id, accounts)

      report = CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert find_row(report.investing.rows, accounts.equipment.id).account_code == nil
      assert Decimal.equal?(report.ending_cash, Decimal.new("3500.00"))
    end

    test "reclassifies rows with account_id-keyed overrides", %{
      tenant: tenant,
      accounts: accounts
    } do
      seed_worked_example(tenant.id, accounts)

      report =
        CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31],
          overrides: %{accounts.loan.id => :operating}
        )

      assert Decimal.equal?(report.operating.total, Decimal.new("14500.00"))
      assert Decimal.equal?(report.financing.total, Decimal.new("-3000.00"))
      assert Decimal.equal?(report.net_change_in_cash, Decimal.new("3500.00"))
      assert report.reconciled?
      assert find_row(report.operating.working_capital, accounts.loan.id)
    end

    test "reads account_id-keyed overrides from tenant settings", %{
      tenant: tenant,
      accounts: accounts
    } do
      seed_worked_example(tenant.id, accounts)

      Platform.update_tenant!(
        tenant,
        %{
          calculation_settings: %{
            "cash_flow_account_classifications" => %{
              accounts.loan.id => "operating"
            }
          }
        }
      )

      report = CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.operating.total, Decimal.new("14500.00"))
      assert Decimal.equal?(report.financing.total, Decimal.new("-3000.00"))
      assert report.reconciled?
      assert find_row(report.operating.working_capital, accounts.loan.id)
    end

    test "keeps depreciation addback out of investing when only depreciation is posted", %{
      tenant: tenant,
      accounts: accounts
    } do
      create_posted_entry(tenant.id, ~D[2025-01-31], [
        debit(accounts.depreciation_expense, "2000.00"),
        credit(accounts.accumulated_depreciation, "2000.00")
      ])

      report = CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31])

      assert Decimal.equal?(report.net_income, Decimal.new("-2000.00"))
      assert Decimal.equal?(report.operating.total, Decimal.new("0.00"))
      assert Decimal.equal?(report.investing.total, Decimal.new("0"))
      assert Decimal.equal?(report.net_change_in_cash, Decimal.new("0.00"))
      assert report.reconciled?
      assert find_row(report.operating.adjustments, accounts.accumulated_depreciation.id)
    end

    test "returns an unreconciled report or raises based on assert_reconciled?", %{
      tenant: tenant,
      accounts: accounts
    } do
      Repo.with_tenant(tenant.id, fn -> insert_cash_only_entry!(tenant.id, accounts.cash.id) end)

      assert_raise ArgumentError, ~r/cash flow statement does not reconcile/, fn ->
        CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31],
          assert_reconciled?: true
        )
      end

      report =
        CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31],
          assert_reconciled?: false
        )

      refute report.reconciled?
      assert Decimal.equal?(report.reconciliation_difference, Decimal.new("-100.00"))
    end

    test "applies dimension filters consistently", %{tenant: tenant, accounts: accounts} do
      create_posted_entry(tenant.id, ~D[2025-01-15], [
        debit(accounts.cash, "100.00", %{"class" => "retail"}),
        credit(accounts.revenue, "100.00", %{"class" => "retail"})
      ])

      create_posted_entry(tenant.id, ~D[2025-01-16], [
        debit(accounts.cash, "50.00"),
        credit(accounts.revenue, "50.00")
      ])

      report =
        CashFlowStatement.generate(tenant.id, ~D[2025-01-01], ~D[2025-01-31],
          dimensions: %{"class" => "retail"}
        )

      assert Decimal.equal?(report.net_income, Decimal.new("100.00"))
      assert Decimal.equal?(report.ending_cash, Decimal.new("100.00"))
      assert report.reconciled?
      assert report.dimensions == %{"class" => "retail"}
    end
  end

  describe "cash classification invariants" do
    test "cashless financing cannot inflate either section alongside real cash movements", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.loan, "100")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-01-11], [
        debit(c.accounts.cash, "60"),
        credit(c.accounts.loan, "60")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-01-12], [
        debit(c.accounts.equipment, "20"),
        credit(c.accounts.cash, "20")
      ])

      report = CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      assert Decimal.eq?(report.investing.total, Decimal.new(-20))
      assert Decimal.eq?(report.financing.total, Decimal.new(60))
      assert Decimal.eq?(report.operating.total, Decimal.new(0))
      assert Decimal.eq?(report.net_change_in_cash, Decimal.new(40))
      assert report.reconciled?
    end

    test "noncash acquisition and its reversal never become cash flows", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.loan, "100")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-02-10], [
        debit(c.accounts.loan, "100"),
        credit(c.accounts.equipment, "100")
      ])

      for {first, last} <- [{~D[2025-01-01], ~D[2025-01-31]}, {~D[2025-02-01], ~D[2025-02-28]}] do
        report = CashFlowStatement.generate(c.tenant.id, first, last)
        assert Decimal.eq?(report.investing.total, Decimal.new(0))
        assert Decimal.eq?(report.financing.total, Decimal.new(0))
        assert report.reconciled?
      end
    end

    test "noncash acquisition through AP reconciles, but later ambiguous settlement requires review",
         c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.ap, "100")
      ])

      report = CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      assert Decimal.eq?(report.operating.total, Decimal.new(0))
      assert Decimal.eq?(report.investing.total, Decimal.new(0))
      assert report.reconciled?

      entry =
        create_posted_entry(c.tenant.id, ~D[2025-02-10], [
          debit(c.accounts.ap, "100"),
          credit(c.accounts.cash, "100")
        ])

      error =
        assert_raise CashFlowClassificationError, fn ->
          CashFlowStatement.generate(c.tenant.id, ~D[2025-02-01], ~D[2025-02-28],
            assert_reconciled?: false
          )
        end

      assert error.entry_id == entry.id
    end

    test "partial cash financing fails even when the net change would reconcile", c do
      entry =
        create_posted_entry(c.tenant.id, ~D[2025-01-10], [
          debit(c.accounts.equipment, "100"),
          credit(c.accounts.loan, "70"),
          credit(c.accounts.cash, "30")
        ])

      for reconcile? <- [true, false] do
        error =
          assert_raise CashFlowClassificationError, fn ->
            CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31],
              assert_reconciled?: reconcile?
            )
          end

        assert error.entry_id == entry.id
      end
    end

    test "cash disposal with a gain requires activity allocation rather than a false operating gain",
         c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.cash, "120"),
        credit(c.accounts.equipment, "100"),
        credit(c.accounts.revenue, "20")
      ])

      assert_raise CashFlowClassificationError, fn ->
        CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      end
    end

    test "gross cash movements cannot be mistaken for cashless financing when cash nets to zero",
         c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.cash, "100"),
        credit(c.accounts.loan, "100"),
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.cash, "100")
      ])

      assert_raise CashFlowClassificationError, fn ->
        CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      end
    end

    test "an incomplete dimension slice cannot establish that an investment was cashless", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100", %{"class" => "retail"}),
        credit(c.accounts.cash, "100")
      ])

      assert_raise CashFlowClassificationError, fn ->
        CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31],
          dimensions: %{"class" => "retail"}
        )
      end
    end
  end

  describe "noncash counterpart and historical clearing symmetry" do
    test "excluded opening equity does not create an operating adjustment", c do
      opening =
        create_account!(c.tenant.id, %{
          source_id: "opening-equity",
          name: "Opening Equity",
          type: "equity",
          sub_type: "opening_balance"
        })

      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(opening, "100")
      ])

      report = CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31])
      assert Decimal.eq?(report.operating.total, Decimal.new(0))
      assert Decimal.eq?(report.investing.total, Decimal.new(0))
      assert Decimal.eq?(report.financing.total, Decimal.new(0))
      assert report.operating.adjustments == []
      assert report.reconciled?
    end

    test "explicit expense addbacks are not duplicated by a noncash financing adjustment", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.operating_expense, "100"),
        credit(c.accounts.loan, "100")
      ])

      for overrides <- [%{}, %{c.accounts.operating_expense.id => :non_cash_addback}] do
        report =
          CashFlowStatement.generate(c.tenant.id, ~D[2025-01-01], ~D[2025-01-31],
            overrides: overrides
          )

        assert Decimal.eq?(report.net_income, Decimal.new(-100))
        assert Decimal.eq?(report.operating.total, Decimal.new(0))
        assert Decimal.eq?(report.financing.total, Decimal.new(0))
        assert [adjustment] = report.operating.adjustments
        assert Decimal.eq?(adjustment.amount, Decimal.new(100))
        assert report.reconciled?
      end
    end

    test "a fully cancelled historical noncash purchase does not poison later operating AP payments",
         c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.ap, "100")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-01-11], [
        debit(c.accounts.ap, "100"),
        credit(c.accounts.equipment, "100")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-02-10], [
        debit(c.accounts.operating_expense, "20"),
        credit(c.accounts.ap, "20")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-02-11], [
        debit(c.accounts.ap, "20"),
        credit(c.accounts.cash, "20")
      ])

      report = CashFlowStatement.generate(c.tenant.id, ~D[2025-02-01], ~D[2025-02-28])
      assert Decimal.eq?(report.operating.total, Decimal.new(-20))
      assert Decimal.eq?(report.investing.total, Decimal.new(0))
      assert report.reconciled?
    end

    test "a later reversal cannot excuse an earlier ambiguous cash settlement", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.ap, "100")
      ])

      cash =
        create_posted_entry(c.tenant.id, ~D[2025-02-10], [
          debit(c.accounts.ap, "100"),
          credit(c.accounts.cash, "100")
        ])

      create_posted_entry(c.tenant.id, ~D[2025-02-11], [
        debit(c.accounts.ap, "100"),
        credit(c.accounts.equipment, "100")
      ])

      error =
        assert_raise CashFlowClassificationError, fn ->
          CashFlowStatement.generate(c.tenant.id, ~D[2025-02-01], ~D[2025-02-28],
            assert_reconciled?: false
          )
        end

      assert error.entry_id == cash.id
    end

    test "partial historical cancellation still requires review of later settlement", c do
      create_posted_entry(c.tenant.id, ~D[2025-01-10], [
        debit(c.accounts.equipment, "100"),
        credit(c.accounts.ap, "100")
      ])

      create_posted_entry(c.tenant.id, ~D[2025-01-11], [
        debit(c.accounts.ap, "40"),
        credit(c.accounts.equipment, "40")
      ])

      cash =
        create_posted_entry(c.tenant.id, ~D[2025-02-10], [
          debit(c.accounts.ap, "60"),
          credit(c.accounts.cash, "60")
        ])

      error =
        assert_raise CashFlowClassificationError, fn ->
          CashFlowStatement.generate(c.tenant.id, ~D[2025-02-01], ~D[2025-02-28])
        end

      assert error.entry_id == cash.id
    end
  end

  describe "classify_account/2" do
    test "classifies default account types and slots" do
      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "asset",
               account_sub_type: "bank"
             }) == :cash

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "asset",
               account_sub_type: "accounts_receivable"
             }) == :operating

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "asset",
               account_sub_type: "fixed"
             }) == :investing

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "liability",
               account_sub_type: "long_term"
             }) == :financing

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "equity",
               account_sub_type: "retained_earnings"
             }) == :exclude

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "asset",
               account_slot: "ar"
             }) == :operating

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "expense",
               account_slot: "unrealized_fx_loss"
             }) == :non_cash_addback

      assert CashFlowStatement.classify_account(%{
               account_id: Ecto.UUID.generate(),
               account_type: "revenue",
               account_slot: "unrealized_fx_gain"
             }) == :non_cash_addback
    end

    test "uses account_id overrides and ignores account_code keys" do
      account_id = Ecto.UUID.generate()

      account = %{
        account_id: account_id,
        account_code: "2000",
        account_type: "liability",
        account_sub_type: "long_term"
      }

      assert CashFlowStatement.classify_account(account, %{account_id => "operating"}) ==
               :operating

      assert CashFlowStatement.classify_account(account, %{"2000" => "operating"}) ==
               :financing
    end
  end

  defp create_accounts(tenant_id) do
    %{
      cash:
        create_account!(tenant_id, %{
          source_id: "cash",
          name: "Cash",
          type: "asset",
          sub_type: "bank",
          slot: "cash"
        }),
      ar:
        create_account!(tenant_id, %{
          source_id: "ar",
          name: "Accounts Receivable",
          type: "asset",
          sub_type: "accounts_receivable"
        }),
      ap:
        create_account!(tenant_id, %{
          source_id: "ap",
          name: "Accounts Payable",
          type: "liability",
          sub_type: "accounts_payable"
        }),
      equipment:
        create_account!(tenant_id, %{
          source_id: "equipment",
          name: "Equipment",
          type: "asset",
          sub_type: "fixed"
        }),
      accumulated_depreciation:
        create_account!(tenant_id, %{
          source_id: "accumulated-depreciation",
          name: "Accumulated Depreciation",
          type: "asset",
          sub_type: "fixed"
        }),
      loan:
        create_account!(tenant_id, %{
          source_id: "loan",
          name: "Long-Term Loan",
          type: "liability",
          sub_type: "long_term"
        }),
      owner_draw:
        create_account!(tenant_id, %{
          source_id: "owner-draw",
          name: "Owner Draw",
          type: "equity",
          sub_type: "owner_equity"
        }),
      revenue:
        create_account!(tenant_id, %{
          source_id: "revenue",
          name: "Service Revenue",
          type: "revenue",
          sub_type: "income"
        }),
      operating_expense:
        create_account!(tenant_id, %{
          source_id: "operating-expense",
          name: "Operating Expense",
          type: "expense",
          sub_type: "expense"
        }),
      depreciation_expense:
        create_account!(tenant_id, %{
          source_id: "depreciation-expense",
          name: "Depreciation Expense",
          type: "expense",
          sub_type: "expense"
        })
    }
  end

  defp create_account!(tenant_id, attrs) do
    attrs =
      Map.merge(
        %{
          tenant_id: tenant_id,
          source_system: "manual",
          active: true
        },
        attrs
      )

    account = Ledger.create_canonical_account!(attrs, tenant: tenant_id)

    account
    |> Ash.Changeset.for_update(:update, %{code: Map.get(attrs, :code)}, tenant: tenant_id)
    |> Ash.update!()
  end

  defp seed_worked_example(tenant_id, accounts) do
    create_posted_entry(tenant_id, ~D[2025-01-10], [
      debit(accounts.cash, "26000.00"),
      debit(accounts.ar, "4000.00"),
      credit(accounts.revenue, "30000.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-12], [
      debit(accounts.operating_expense, "16500.00"),
      credit(accounts.cash, "16500.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-15], [
      debit(accounts.operating_expense, "1500.00"),
      credit(accounts.ap, "1500.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-20], [
      debit(accounts.depreciation_expense, "2000.00"),
      credit(accounts.accumulated_depreciation, "2000.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-22], [
      debit(accounts.equipment, "8000.00"),
      credit(accounts.cash, "8000.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-24], [
      debit(accounts.owner_draw, "3000.00"),
      credit(accounts.cash, "3000.00")
    ])

    create_posted_entry(tenant_id, ~D[2025-01-26], [
      debit(accounts.cash, "5000.00"),
      credit(accounts.loan, "5000.00")
    ])
  end

  defp debit(account, amount, dimensions \\ %{}) do
    %{
      account_id: account.id,
      debit_amount: Decimal.new(amount),
      dimensions: dimensions
    }
  end

  defp credit(account, amount, dimensions \\ %{}) do
    %{
      account_id: account.id,
      credit_amount: Decimal.new(amount),
      dimensions: dimensions
    }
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

  defp insert_cash_only_entry!(tenant_id, cash_account_id) do
    now = DateTime.utc_now()

    Repo.insert!(%JournalEntry{
      id: Ecto.UUID.generate(),
      tenant_id: tenant_id,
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
        %JournalEntryLine{
          id: Ecto.UUID.generate(),
          tenant_id: tenant_id,
          line_number: 1,
          account_id: cash_account_id,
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
  end

  defp find_row(rows, account_id) do
    Enum.find(rows, &(&1.account_id == account_id))
  end
end
