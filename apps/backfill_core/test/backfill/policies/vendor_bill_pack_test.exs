# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.VendorBillPackTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Policies.VendorBillPack
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.Item

  import Backfill.TenantsFixtures

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("500.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "vendor" => %{"name" => "Acme Supplies"},
        "vendor_id" => "vendor_123"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    expense_id = Ecto.UUID.generate()
    inventory_id = Ecto.UUID.generate()
    shipping_cost_id = Ecto.UUID.generate()
    ap_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "expense" => %{id: expense_id, code: nil},
        "inventory" => %{id: inventory_id, code: nil},
        "shipping_cost" => %{id: shipping_cost_id, code: nil},
        "ap" => %{id: ap_id, code: nil}
      },
      expense_id: expense_id,
      inventory_id: inventory_id,
      shipping_cost_id: shipping_cost_id,
      ap_id: ap_id
    }
  end

  describe "execute/2" do
    test "transforms vendor bill into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = VendorBillPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Acme Supplies"
      assert length(result.lines) == 2

      # Verify Expense Debit
      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      assert expense.debit_amount == Decimal.new("500.00")
      assert expense.credit_amount == nil

      # Verify AP Credit
      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap.credit_amount == Decimal.new("500.00")
      assert ap.debit_amount == nil
    end

    test "posts shipping lines to shipping cost" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("105.00"),
          lines: [
            %{
              description: "Packing materials",
              amount: "100.00",
              line_type: "expense",
              id: Ecto.UUID.generate()
            },
            %{
              description: "Inbound freight",
              amount: "5.00",
              line_type: "shipping",
              id: Ecto.UUID.generate()
            }
          ]
        })

      assert {:ok, result} = VendorBillPack.execute(version, config)

      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      shipping = Enum.find(result.lines, &(&1.account_id == config.shipping_cost_id))
      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))

      assert expense.debit_amount == Decimal.new("100.00")
      assert shipping.debit_amount == Decimal.new("5.00")
      assert ap.credit_amount == Decimal.new("105.00")
    end

    test "handles vendor bill with line items" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("300.00"),
          lines: [
            %{
              description: "Office Supplies",
              amount: "200.00",
              line_type: "expense",
              id: Ecto.UUID.generate()
            },
            %{
              description: "Raw Materials",
              amount: "100.00",
              line_type: "inventory",
              id: Ecto.UUID.generate()
            }
          ]
        })

      {:ok, result} = VendorBillPack.execute(version, config)

      assert length(result.lines) == 3

      # Verify expense lines
      expense_lines =
        Enum.filter(
          result.lines,
          &(&1.account_id in [config.expense_id, config.inventory_id] && &1.debit_amount != nil)
        )

      assert length(expense_lines) == 2

      total_debits =
        expense_lines
        |> Enum.map(&(&1.debit_amount || Decimal.new("0")))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)

      assert Decimal.equal?(total_debits, Decimal.new("300.00"))
    end

    test "handles UI-style product payload lines" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("125.00"),
          payload: %{
            "vendor" => %{"name" => "Acme Supplies"},
            "vendor_id" => "vendor_123",
            "lines" => [
              %{
                "description" => "UI product line",
                "amount" => "125.00",
                "line_type" => "product",
                "account_id" => config.expense_id
              }
            ]
          }
        })

      {:ok, result} = VendorBillPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      credit_line = Enum.find(result.lines, &(&1.credit_amount != nil))

      assert debit_line.account_id == config.expense_id
      assert debit_line.debit_amount == Decimal.new("125.00")
      assert credit_line.account_id == config.ap_id
      assert credit_line.credit_amount == Decimal.new("125.00")
    end

    test "includes vendor reference in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = VendorBillPack.execute(version, config)

      ap_line = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap_line.dimensions == %{"vendor_id" => "vendor_123"}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        VendorBillPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      expense_id = Ecto.UUID.generate()
      config = %{account_map: %{"expense" => %{id: expense_id, code: nil}}}

      assert_raise ConfigError, ~r/Missing required slot assignments.*ap/, fn ->
        VendorBillPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = VendorBillPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("1234.56")})

      {:ok, result} = VendorBillPack.execute(version, valid_config())

      debits =
        result.lines
        |> Enum.map(&(&1.debit_amount || Decimal.new("0")))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)

      credits =
        result.lines
        |> Enum.map(&(&1.credit_amount || Decimal.new("0")))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)

      assert Decimal.equal?(debits, credits)
    end
  end

  describe "execute/2 - three-tier account resolution" do
    setup do
      tenant = tenant_fixture()

      {:ok, ap_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "AP",
            type: "liability",
            source_system: "manual",
            source_id: "ap_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "General Expense",
            type: "expense",
            source_system: "manual",
            source_id: "exp_#{Ecto.UUID.generate()}",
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
            source_id: "pexp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, item} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "vb-item-#{Ecto.UUID.generate()}",
          name: "Purchased Item",
          item_type: :service,
          is_sold: false,
          is_purchased: true,
          expense_account_id: product_expense_account.id
        })
        |> Ash.create(tenant: tenant.id)

      {:ok,
       tenant: tenant,
       ap_account: ap_account,
       expense_account: expense_account,
       product_expense_account: product_expense_account,
       item: item}
    end

    test "tier 1: explicit account_id overrides slot", %{
      tenant: tenant,
      ap_account: ap_account,
      expense_account: expense_account
    } do
      explicit_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("500.00"),
          payload: %{
            "vendor" => %{"name" => "Test Vendor"},
            "vendor_id" => "v1",
            "lines" => [
              %{
                "description" => "Line with explicit account",
                "amount" => "500.00",
                "line_type" => "expense",
                "account_id" => explicit_id
              }
            ]
          }
        })

      config = %{
        account_map: %{
          "ap" => %{id: ap_account.id, code: nil},
          "expense" => %{id: expense_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = VendorBillPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == explicit_id
    end

    test "tier 2: product lookup resolves expense account", %{
      tenant: tenant,
      ap_account: ap_account,
      expense_account: expense_account,
      product_expense_account: product_expense_account,
      item: item
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("500.00"),
          payload: %{
            "vendor" => %{"name" => "Test Vendor"},
            "vendor_id" => "v1",
            "lines" => [
              %{
                "description" => "Line with product",
                "amount" => "500.00",
                "line_type" => "expense",
                "product_id" => item.id
              }
            ]
          }
        })

      config = %{
        account_map: %{
          "ap" => %{id: ap_account.id, code: nil},
          "expense" => %{id: expense_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = VendorBillPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == product_expense_account.id
    end

    test "tier 3: falls back to expense slot", %{
      tenant: tenant,
      ap_account: ap_account,
      expense_account: expense_account
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("500.00"),
          payload: %{
            "vendor" => %{"name" => "Test Vendor"},
            "vendor_id" => "v1",
            "lines" => [
              %{
                "description" => "Plain expense line",
                "amount" => "500.00",
                "line_type" => "expense"
              }
            ]
          }
        })

      config = %{
        account_map: %{
          "ap" => %{id: ap_account.id, code: nil},
          "expense" => %{id: expense_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = VendorBillPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == expense_account.id
    end

    test "raises ConfigError when expense slot missing and no line-level resolution", %{
      tenant: tenant,
      ap_account: ap_account
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("500.00"),
          payload: %{
            "vendor" => %{"name" => "Test Vendor"},
            "vendor_id" => "v1",
            "lines" => [
              %{
                "description" => "No account info",
                "amount" => "500.00",
                "line_type" => "expense"
              }
            ]
          }
        })

      config = %{
        account_map: %{
          "ap" => %{id: ap_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      assert_raise ConfigError, ~r/Could not resolve account/, fn ->
        VendorBillPack.execute(version, config)
      end
    end
  end

  describe "vat" do
    defp vat_version(attrs \\ %{}) do
      version_fixture(
        Map.merge(
          %{
            currency: "EUR",
            total_amount: Decimal.new("32.50"),
            payload: %{
              "vendor_name" => "Le Bistrot",
              "vendor_id" => "vendor_bistrot",
              "tax_amount" => "4.32",
              "metadata" => %{"vat_allocation" => "shared"},
              "lines" => [
                %{
                  "line_key" => "l1",
                  "description" => "Food",
                  "amount" => "18.18",
                  "line_type" => "product"
                },
                %{
                  "line_key" => "l2",
                  "description" => "Wine",
                  "amount" => "10.00",
                  "line_type" => "product"
                },
                %{
                  "line_key" => "l3",
                  "description" => "TVA 10 %",
                  "amount" => "1.82",
                  "line_type" => "tax",
                  "tax_rate" => "10"
                },
                %{
                  "line_key" => "l4",
                  "description" => "TVA 20 %",
                  "amount" => "2.50",
                  "line_type" => "tax",
                  "tax_rate" => "20"
                }
              ]
            }
          },
          attrs
        )
      )
    end

    defp vat_config(vat_settings) do
      config = valid_config()
      recoverable = Ecto.UUID.generate()

      config
      |> put_in([:account_map, "tax_recoverable"], %{id: recoverable, code: nil})
      |> Map.put(:tax_recoverable_id, recoverable)
      |> Map.put(:tenant_settings, %{vat_settings: vat_settings})
    end

    defp with_allocation(version, allocation),
      do: put_in(version.payload["metadata"]["vat_allocation"], allocation)

    defp debits(lines, account_id) do
      lines
      |> Enum.filter(&(&1.account_id == account_id and &1.debit_amount))
      |> Enum.map(&Decimal.to_string(&1.debit_amount))
      |> Enum.sort()
    end

    defp assert_balanced(lines) do
      sum = fn field ->
        lines
        |> Enum.map(&(Map.get(&1, field) || Decimal.new(0)))
        |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
      end

      assert Decimal.equal?(sum.(:debit_amount), sum.(:credit_amount))
    end

    test "full deduction debits tax lines to tax_recoverable" do
      config = vat_config(%{"deduction" => "full"})
      assert {:ok, result} = VendorBillPack.execute(vat_version(), config)

      assert debits(result.lines, config.expense_id) == ["10.00", "18.18"]
      assert debits(result.lines, config.tax_recoverable_id) == ["1.82", "2.50"]
      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert Decimal.equal?(ap.credit_amount, Decimal.new("32.50"))
      assert_balanced(result.lines)
    end

    test "partial 60 % on a shared bill splits each tax line" do
      config = vat_config(%{"deduction" => "partial", "coefficient" => "60"})
      assert {:ok, result} = VendorBillPack.execute(vat_version(), config)

      assert debits(result.lines, config.tax_recoverable_id) == ["1.09", "1.50"]
      assert debits(result.lines, config.expense_id) == ["0.73", "1.00", "10.00", "18.18"]
      assert_balanced(result.lines)
    end

    test "a taxed bill is fully deductible under partial" do
      config = vat_config(%{"deduction" => "partial", "coefficient" => "60"})

      assert {:ok, result} =
               VendorBillPack.execute(with_allocation(vat_version(), "taxed"), config)

      assert debits(result.lines, config.tax_recoverable_id) == ["1.82", "2.50"]
    end

    test "an exempt bill puts all VAT in expense under partial" do
      config = vat_config(%{"deduction" => "partial", "coefficient" => "60"})

      assert {:ok, result} =
               VendorBillPack.execute(with_allocation(vat_version(), "exempt"), config)

      assert debits(result.lines, config.tax_recoverable_id) == []
      assert debits(result.lines, config.expense_id) == ["1.82", "10.00", "18.18", "2.50"]
      assert_balanced(result.lines)
    end

    test "no deduction puts all VAT in expense and needs no tax_recoverable slot" do
      config =
        vat_config(%{"deduction" => "none"})
        |> update_in([:account_map], &Map.delete(&1, "tax_recoverable"))

      assert {:ok, result} = VendorBillPack.execute(vat_version(), config)
      assert debits(result.lines, config.expense_id) == ["1.82", "10.00", "18.18", "2.50"]
      assert_balanced(result.lines)
    end

    test "unset deduction with VAT raises ConfigError" do
      assert_raise ConfigError, ~r/VAT deduction is not set/, fn ->
        VendorBillPack.execute(vat_version(), vat_config(%{}))
      end
    end

    test "unset deduction without VAT posts as before" do
      assert {:ok, result} = VendorBillPack.execute(version_fixture(), vat_config(%{}))
      assert length(result.lines) == 2
    end

    test "full deduction without the tax_recoverable slot raises ConfigError" do
      config =
        vat_config(%{"deduction" => "full"})
        |> update_in([:account_map], &Map.delete(&1, "tax_recoverable"))

      assert_raise ConfigError, ~r/tax_recoverable/, fn ->
        VendorBillPack.execute(vat_version(), config)
      end
    end

    test "header tax_amount without tax lines is one recoverable line" do
      config = vat_config(%{"deduction" => "full"})

      version =
        vat_version(%{
          total_amount: Decimal.new("120.00"),
          payload: %{
            "vendor_name" => "SNCF",
            "vendor_id" => "vendor_sncf",
            "tax_amount" => "20.00",
            "lines" => [%{"line_key" => "l1", "description" => "Train", "amount" => "100.00"}]
          }
        })

      assert {:ok, result} = VendorBillPack.execute(version, config)
      assert debits(result.lines, config.tax_recoverable_id) == ["20.00"]
      assert_balanced(result.lines)
    end

    test "header tax_amount over TTC lines is ignored, as before the fork" do
      config = vat_config(%{"deduction" => "full"})

      version =
        vat_version(%{
          total_amount: Decimal.new("120.00"),
          payload: %{
            "vendor_name" => "SNCF",
            "vendor_id" => "vendor_sncf",
            "tax_amount" => "20.00",
            "lines" => [%{"line_key" => "l1", "description" => "Train", "amount" => "120.00"}]
          }
        })

      assert {:ok, result} = VendorBillPack.execute(version, config)
      assert debits(result.lines, config.tax_recoverable_id) == []
      assert_balanced(result.lines)
    end

    test "header tax_amount on a bill without lines is ignored" do
      config = vat_config(%{"deduction" => "full"})

      version =
        vat_version(%{
          total_amount: Decimal.new("120.00"),
          payload: %{
            "vendor_name" => "SNCF",
            "vendor_id" => "vendor_sncf",
            "tax_amount" => "20.00"
          }
        })

      assert {:ok, result} = VendorBillPack.execute(version, config)
      assert debits(result.lines, config.tax_recoverable_id) == []
      assert_balanced(result.lines)
    end

    test "a zero tax line posts nothing" do
      config = vat_config(%{"deduction" => "full"})

      version =
        vat_version(%{
          total_amount: Decimal.new("100.00"),
          payload: %{
            "vendor_name" => "Bakery",
            "vendor_id" => "vendor_bakery",
            "lines" => [
              %{"line_key" => "l1", "description" => "Bread", "amount" => "100.00"},
              %{
                "line_key" => "l2",
                "description" => "TVA 0 %",
                "amount" => "0.00",
                "line_type" => "tax"
              }
            ]
          }
        })

      assert {:ok, result} = VendorBillPack.execute(version, config)
      assert debits(result.lines, config.tax_recoverable_id) == []
      assert length(result.lines) == 2
    end
  end
end
