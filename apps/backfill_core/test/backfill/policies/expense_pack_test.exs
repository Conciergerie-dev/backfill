# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.ExpensePackTest do
  use Backfill.DataCase, async: false
  alias Backfill.Domains.Ledger
  alias Backfill.Policies
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Policies.ExpensePack
  alias Backfill.PoliciesFixtures
  alias Backfill.Resources.CanonicalVersion
  import Backfill.TenantsFixtures

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("125.00"),
      document_date: Date.utc_today(),
      payload: %{
        "expense_id" => "exp_123abc",
        "vendor_name" => "Office Depot",
        "category" => "Office Supplies",
        "description" => "Printer paper and toner"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  # Creates a config with account_map containing account IDs
  defp config_with_accounts(expense_account_id, cash_account_id, tenant_id \\ nil) do
    config = %{
      account_map: %{
        "expense" => %{id: expense_account_id, code: nil},
        "cash" => %{id: cash_account_id, code: nil}
      }
    }

    if tenant_id, do: Map.put(config, :tenant_id, tenant_id), else: config
  end

  describe "execute/2 with account_id" do
    setup do
      tenant = tenant_fixture()

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "General Expense",
            type: "expense",
            source_system: "manual",
            source_id: "test_expense_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "test_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, expense_account: expense_account, cash_account: cash_account}
    end

    test "leaves the vendor out of the memo when there is none", context do
      version =
        version_fixture(%{payload: %{"expense_id" => "exp_1", "description" => "BUSITEL"}})

      config = config_with_accounts(context.expense_account.id, context.cash_account.id)

      assert {:ok, %{entry: %{memo: "Expense - BUSITEL"}}} = ExpensePack.execute(version, config)
    end

    test "transforms expense into balanced journal entry using account_id", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture()
      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      assert result.entry.memo =~ "Office Supplies"
      assert result.entry.status == :draft

      assert length(result.lines) == 2

      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == expense_account.id
      assert expense_line.debit_amount == Decimal.new("125.00")
      assert expense_line.credit_amount == nil

      cash_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert cash_line.account_id == cash_account.id
      assert cash_line.credit_amount == Decimal.new("125.00")
      assert cash_line.debit_amount == nil
    end

    test "capitalizes equipment using its UUID instead of the default expense account", %{
      tenant: tenant,
      expense_account: expense_account,
      cash_account: cash_account
    } do
      equipment =
        Ledger.create_canonical_account!(
          %{
            tenant_id: tenant.id,
            name: "Computers and tablets",
            type: "asset",
            sub_type: "fixed",
            code: nil,
            source_system: "manual",
            source_id: "equipment-#{Ecto.UUID.generate()}"
          },
          tenant: tenant.id
        )

      version =
        version_fixture(%{
          total_amount: Decimal.new("1355.34"),
          payload: %{
            "transaction_type" => "expense",
            "expense_account_id" => equipment.id,
            "payment_account_id" => cash_account.id
          }
        })

      config = config_with_accounts(expense_account.id, cash_account.id)
      assert {:ok, result} = ExpensePack.execute(version, config)
      assert length(result.lines) == 2
      asset_line = Enum.find(result.lines, &(&1.account_id == equipment.id))
      bank_line = Enum.find(result.lines, &(&1.account_id == cash_account.id))
      assert Decimal.equal?(asset_line.debit_amount, Decimal.new("1355.34"))
      assert Decimal.equal?(bank_line.credit_amount, Decimal.new("1355.34"))
      refute Enum.any?(result.lines, &(&1.account_id == expense_account.id))
    end

    test "creates balanced entry (debits equal credits)", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture(%{total_amount: Decimal.new("500.00")})
      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      total_debits =
        result.lines
        |> Enum.map(& &1.debit_amount)
        |> Enum.reject(&is_nil/1)
        |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

      total_credits =
        result.lines
        |> Enum.map(& &1.credit_amount)
        |> Enum.reject(&is_nil/1)
        |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

      assert Decimal.equal?(total_debits, total_credits)
      assert Decimal.equal?(total_debits, Decimal.new("500.00"))
    end
  end

  describe "execute/2 - VAT" do
    defp vat_config(settings) do
      %{
        account_map: %{
          "expense" => %{id: "expense-account", code: nil},
          "cash" => %{id: "cash-account", code: nil},
          "tax_recoverable" => %{id: "vat-account", code: nil}
        },
        tenant_settings: %{vat_settings: settings}
      }
    end

    defp vat_expense(payload_overrides \\ %{}) do
      version_fixture(%{
        currency: "EUR",
        total_amount: Decimal.new("120.00"),
        payload:
          Map.merge(
            %{
              "description" => "Train",
              "tax_amount" => "20.00",
              "lines" => [
                %{"line_key" => "l1", "line_type" => "product", "amount" => "100.00"},
                %{
                  "line_key" => "l2",
                  "line_type" => "tax",
                  "amount" => "20.00",
                  "tax_rate" => "20",
                  "taxable_amount" => "100.00",
                  "tax_amount" => "20.00"
                }
              ]
            },
            payload_overrides
          )
      })
    end

    defp amount_on(lines, account, side) do
      lines
      |> Enum.filter(&(&1.account_id == account))
      |> Enum.map(&(Map.get(&1, side) || Decimal.new(0)))
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
    end

    test "full deduction debits VAT to tax_recoverable and credits payment at the total" do
      {:ok, result} = ExpensePack.execute(vat_expense(), vat_config(%{"deduction" => "full"}))

      assert Decimal.equal?(amount_on(result.lines, "expense-account", :debit_amount), "100.00")
      assert Decimal.equal?(amount_on(result.lines, "vat-account", :debit_amount), "20.00")
      assert Decimal.equal?(amount_on(result.lines, "cash-account", :credit_amount), "120.00")
    end

    test "partial splits VAT" do
      settings = %{"deduction" => "partial", "coefficient" => "60"}
      {:ok, result} = ExpensePack.execute(vat_expense(), vat_config(settings))

      assert Decimal.equal?(amount_on(result.lines, "vat-account", :debit_amount), "12.00")
      assert Decimal.equal?(amount_on(result.lines, "expense-account", :debit_amount), "108.00")
      assert Decimal.equal?(amount_on(result.lines, "cash-account", :credit_amount), "120.00")
    end

    test "a refund credits tax_recoverable" do
      version = vat_expense(%{"transaction_type" => "refund"})
      {:ok, result} = ExpensePack.execute(version, vat_config(%{"deduction" => "full"}))

      assert Decimal.equal?(amount_on(result.lines, "vat-account", :credit_amount), "20.00")
      assert Decimal.equal?(amount_on(result.lines, "expense-account", :credit_amount), "100.00")
      assert Decimal.equal?(amount_on(result.lines, "cash-account", :debit_amount), "120.00")
    end

    test "an expense without VAT posts as before" do
      version = version_fixture(%{currency: "EUR", total_amount: Decimal.new("50.00")})
      {:ok, result} = ExpensePack.execute(version, vat_config(nil))

      assert Decimal.equal?(amount_on(result.lines, "expense-account", :debit_amount), "50.00")
      assert Decimal.equal?(amount_on(result.lines, "cash-account", :credit_amount), "50.00")
      assert amount_on(result.lines, "vat-account", :debit_amount) |> Decimal.equal?(0)
    end
  end

  describe "execute/2 - validation" do
    setup do
      tenant = tenant_fixture()

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Expense",
            type: "expense",
            source_system: "manual",
            source_id: "val_exp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "val_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account: expense_account, cash_account: cash_account}
    end

    test "raises ValidationError for missing currency", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture(%{currency: nil})
      config = config_with_accounts(expense_account.id, cash_account.id)

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        ExpensePack.execute(version, config)
      end
    end

    test "raises ValidationError for missing total_amount", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture(%{total_amount: nil})
      config = config_with_accounts(expense_account.id, cash_account.id)

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        ExpensePack.execute(version, config)
      end
    end
  end

  describe "execute/2 - configuration errors" do
    test "raises ConfigError for missing expense slot" do
      cash_id = Ecto.UUID.generate()
      config = %{account_map: %{"cash" => %{id: cash_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/No expense account resolved/, fn ->
        ExpensePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing cash slot" do
      expense_id = Ecto.UUID.generate()
      config = %{account_map: %{"expense" => %{id: expense_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/No payment account resolved/, fn ->
        ExpensePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        ExpensePack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - posting rules with account_id" do
    setup do
      tenant = tenant_fixture()

      {:ok, default_expense} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Default Expense",
            type: "expense",
            source_system: "manual",
            source_id: "pr_def_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, software_expense} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Software Expenses",
            type: "expense",
            source_system: "manual",
            source_id: "pr_sw_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, travel_expense} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Travel Expenses",
            type: "expense",
            source_system: "manual",
            source_id: "pr_tr_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "pr_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok,
       tenant: tenant,
       default_expense: default_expense,
       software_expense: software_expense,
       travel_expense: travel_expense,
       cash_account: cash_account}
    end

    test "uses posting rule account_id when category matches", %{
      tenant: tenant,
      default_expense: default_expense,
      software_expense: software_expense,
      cash_account: cash_account
    } do
      # Create posting rule with account_id
      {:ok, _policy} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: Software",
            policy_type: "custom",
            category: "custom",
            status: "active",
            priority: 100,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "Software"},
              "target_account_id" => software_expense.id
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          payload: %{
            "expense_id" => "exp_software",
            "vendor_name" => "Adobe",
            "category" => "Software",
            "description" => "Creative Cloud"
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      # Should use software_expense from posting rule, not default_expense from slot
      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == software_expense.id
    end

    test "falls back to slot account when no rule matches", %{
      tenant: tenant,
      default_expense: default_expense,
      software_expense: software_expense,
      cash_account: cash_account
    } do
      # Create posting rule for Software only
      {:ok, _policy} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: Software",
            policy_type: "custom",
            category: "custom",
            status: "active",
            priority: 100,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "Software"},
              "target_account_id" => software_expense.id
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      # But use Office Supplies category that doesn't match
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          payload: %{
            "expense_id" => "exp_office",
            "vendor_name" => "Staples",
            "category" => "Office Supplies",
            "description" => "Paper"
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      # Should fall back to default_expense from slot
      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == default_expense.id
    end

    test "falls back to slot when no posting rules exist", %{
      tenant: tenant,
      default_expense: default_expense,
      cash_account: cash_account
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          payload: %{
            "expense_id" => "exp_no_rules",
            "vendor_name" => "Office Depot",
            "category" => "Office Supplies"
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == default_expense.id
    end

    test "ignores draft rules during execution", %{
      tenant: tenant,
      default_expense: default_expense,
      software_expense: software_expense,
      cash_account: cash_account
    } do
      # Create a draft posting rule (should be ignored)
      {:ok, _policy} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: Software (Draft)",
            policy_type: "custom",
            category: "custom",
            status: "draft",
            priority: 100,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "Software"},
              "target_account_id" => software_expense.id
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          payload: %{
            "expense_id" => "exp_draft_test",
            "vendor_name" => "Adobe",
            "category" => "Software"
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      # Should fall back to default_expense because draft rules are ignored
      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == default_expense.id
    end

    test "higher priority rule wins when multiple match", %{
      tenant: tenant,
      default_expense: default_expense,
      software_expense: software_expense,
      travel_expense: travel_expense,
      cash_account: cash_account
    } do
      # Create two rules for same category with different priorities
      {:ok, _low_priority} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: Software (Low Priority)",
            policy_type: "custom",
            category: "custom",
            status: "active",
            priority: 200,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "Software"},
              "target_account_id" => travel_expense.id
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      {:ok, _high_priority} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: Software (High Priority)",
            policy_type: "custom",
            category: "custom",
            status: "active",
            priority: 50,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "Software"},
              "target_account_id" => software_expense.id
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          payload: %{
            "expense_id" => "exp_priority",
            "vendor_name" => "Microsoft",
            "category" => "Software"
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      # Should use software_expense from higher priority rule (lower number = higher priority)
      expense_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense_line.account_id == software_expense.id
    end
  end

  describe "execute/2 - multi-line expenses" do
    setup do
      tenant = tenant_fixture()

      {:ok, default_expense} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Operating Expenses",
            type: "expense",
            source_system: "manual",
            source_id: "ml_def_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, fixed_assets} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Fixed Assets",
            type: "expense",
            source_system: "manual",
            source_id: "ml_fa_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, prepaid_expenses} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Prepaid Expenses",
            type: "expense",
            source_system: "manual",
            source_id: "ml_pe_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "ml_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok,
       tenant: tenant,
       default_expense: default_expense,
       fixed_assets: fixed_assets,
       prepaid_expenses: prepaid_expenses,
       cash_account: cash_account}
    end

    test "uses canonical lines with per-line expense_account_id for each line item", %{
      default_expense: default_expense,
      fixed_assets: fixed_assets,
      prepaid_expenses: prepaid_expenses,
      cash_account: cash_account
    } do
      version =
        version_fixture(%{
          total_amount: Decimal.new("300.00"),
          payload: %{
            "expense_id" => "exp_multi",
            "vendor_name" => "Apple",
            "category" => "Equipment",
            "description" => "MacBook and accessories",
            "dimensions" => %{"department" => "ops"},
            "lines" => [
              %{
                "line_ref" => "li_1",
                "amount" => "200.00",
                "description" => "MacBook Pro",
                "expense_account_id" => fixed_assets.id,
                "dimensions" => %{"class" => "hardware"}
              },
              %{
                "line_ref" => "li_2",
                "amount" => "100.00",
                "description" => "AppleCare",
                "expense_account_id" => prepaid_expenses.id,
                "dimensions" => %{"location" => "hq"}
              }
            ]
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      # 3 lines: 2 expense debits + 1 cash credit
      assert length(result.lines) == 3

      debit_lines =
        result.lines
        |> Enum.filter(&(&1.debit_amount != nil))
        |> Enum.sort_by(& &1.line_number)

      credit_lines = Enum.filter(result.lines, &(&1.credit_amount != nil))

      assert length(debit_lines) == 2
      assert length(credit_lines) == 1

      # Line 1: Fixed Assets $200
      assert Enum.at(debit_lines, 0).account_id == fixed_assets.id
      assert Enum.at(debit_lines, 0).debit_amount == Decimal.new("200.00")
      assert Enum.at(debit_lines, 0).source_line_id == "li_1"
      assert Enum.at(debit_lines, 0).dimensions["department"] == "ops"
      assert Enum.at(debit_lines, 0).dimensions["class"] == "hardware"

      # Line 2: Prepaid Expenses $100
      assert Enum.at(debit_lines, 1).account_id == prepaid_expenses.id
      assert Enum.at(debit_lines, 1).debit_amount == Decimal.new("100.00")
      assert Enum.at(debit_lines, 1).source_line_id == "li_2"
      assert Enum.at(debit_lines, 1).dimensions["department"] == "ops"
      assert Enum.at(debit_lines, 1).dimensions["location"] == "hq"

      # Credit line: Cash $300
      assert hd(credit_lines).account_id == cash_account.id
      assert hd(credit_lines).credit_amount == Decimal.new("300.00")
    end

    test "falls back to default expense account when line has no expense_account_id", %{
      default_expense: default_expense,
      fixed_assets: fixed_assets,
      cash_account: cash_account
    } do
      version =
        version_fixture(%{
          total_amount: Decimal.new("250.00"),
          payload: %{
            "expense_id" => "exp_partial",
            "vendor_name" => "Staples",
            "category" => "Supplies",
            "line_items" => [
              %{
                "id" => "li_1",
                "amount" => "150.00",
                "description" => "Desk",
                "expense_account_id" => fixed_assets.id
              },
              %{
                "id" => "li_2",
                "amount" => "100.00",
                "description" => "Paper"
              }
            ]
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      debit_lines =
        result.lines
        |> Enum.filter(&(&1.debit_amount != nil))
        |> Enum.sort_by(& &1.line_number)

      # Line 1: Fixed Assets $150
      assert Enum.at(debit_lines, 0).account_id == fixed_assets.id

      # Line 2: falls back to default expense account
      assert Enum.at(debit_lines, 1).account_id == default_expense.id
    end
  end

  describe "execute/2 - product catalog lookup (tier 2)" do
    setup do
      tenant = tenant_fixture()

      {:ok, default_expense} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Default Expense",
            type: "expense",
            source_system: "manual",
            source_id: "t2_def_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, product_expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Product Expense",
            type: "expense",
            source_system: "manual",
            source_id: "t2_pe_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "t2_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, item} =
        Backfill.Resources.Finance.Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "exp-item-#{Ecto.UUID.generate()}",
          name: "Purchased Service",
          item_type: :service,
          is_sold: false,
          is_purchased: true,
          expense_account_id: product_expense_account.id
        })
        |> Ash.create(tenant: tenant.id)

      {:ok,
       tenant: tenant,
       default_expense: default_expense,
       product_expense_account: product_expense_account,
       cash_account: cash_account,
       item: item}
    end

    test "uses product expense account when line has product_id", %{
      tenant: tenant,
      default_expense: default_expense,
      product_expense_account: product_expense_account,
      cash_account: cash_account,
      item: item
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          payload: %{
            "expense_id" => "exp_product",
            "vendor_name" => "Vendor",
            "category" => "Services",
            "line_items" => [
              %{
                "id" => "li_1",
                "amount" => "100.00",
                "description" => "Service with product",
                "product_id" => item.id
              }
            ]
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == product_expense_account.id
    end

    test "explicit expense_account_id wins over product lookup", %{
      tenant: tenant,
      default_expense: default_expense,
      cash_account: cash_account,
      item: item
    } do
      explicit_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          payload: %{
            "expense_id" => "exp_explicit",
            "vendor_name" => "Vendor",
            "category" => "Services",
            "line_items" => [
              %{
                "id" => "li_1",
                "amount" => "100.00",
                "description" => "Has both explicit and product",
                "expense_account_id" => explicit_id,
                "product_id" => item.id
              }
            ]
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == explicit_id
    end

    test "falls back to slot when product has no expense account", %{
      tenant: tenant,
      default_expense: default_expense,
      cash_account: cash_account
    } do
      # Create a revenue account for the item (required by validation)
      {:ok, revenue_acct} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Revenue for item",
            type: "income",
            source_system: "manual",
            source_id: "t2_rev_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      # Create item without expense_account_id
      {:ok, item_no_account} =
        Backfill.Resources.Finance.Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "no-exp-#{Ecto.UUID.generate()}",
          name: "Product No Expense Account",
          item_type: :service,
          is_sold: true,
          is_purchased: false,
          revenue_account_id: revenue_acct.id
        })
        |> Ash.create(tenant: tenant.id)

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          payload: %{
            "expense_id" => "exp_no_acct",
            "vendor_name" => "Vendor",
            "category" => "Misc",
            "line_items" => [
              %{
                "id" => "li_1",
                "amount" => "100.00",
                "description" => "Product without expense account",
                "product_id" => item_no_account.id
              }
            ]
          }
        })

      config = config_with_accounts(default_expense.id, cash_account.id, tenant.id)

      {:ok, result} = ExpensePack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == default_expense.id
    end
  end

  describe "execute/2 - provenance" do
    setup do
      tenant = tenant_fixture()

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Expense",
            type: "expense",
            source_system: "manual",
            source_id: "prov_exp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "prov_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account: expense_account, cash_account: cash_account}
    end

    test "sets source_version_id on all lines", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture()
      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    setup do
      tenant = tenant_fixture()

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Expense",
            type: "expense",
            source_system: "manual",
            source_id: "dim_exp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "dim_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account: expense_account, cash_account: cash_account}
    end

    test "includes expense context in dimensions", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "expense_id" => "exp_dim",
            "vendor_id" => "vendor_123",
            "category" => "Software",
            "payment_method" => "credit_card"
          }
        })

      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      line = hd(result.lines)
      assert line.dimensions["expense_id"] == "exp_dim"
      assert line.dimensions["vendor_id"] == "vendor_123"
      assert line.dimensions["category"] == "Software"
      assert line.dimensions["payment_method"] == "credit_card"
    end
  end

  describe "execute/2 - entry date" do
    setup do
      tenant = tenant_fixture()

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Expense",
            type: "expense",
            source_system: "manual",
            source_id: "date_exp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, cash_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            type: "asset",
            source_system: "manual",
            source_id: "date_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account: expense_account, cash_account: cash_account}
    end

    test "uses document_date for entry_date", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version = version_fixture(%{document_date: ~D[2024-08-15]})
      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      assert result.entry.entry_date == ~D[2024-08-15]
    end

    test "falls back to recorded_at when document_date is nil", %{
      expense_account: expense_account,
      cash_account: cash_account
    } do
      version =
        version_fixture(%{
          document_date: nil,
          recorded_at: ~U[2024-09-20 14:30:00Z]
        })

      config = config_with_accounts(expense_account.id, cash_account.id)

      {:ok, result} = ExpensePack.execute(version, config)

      assert result.entry.entry_date == ~D[2024-09-20]
    end
  end
end
