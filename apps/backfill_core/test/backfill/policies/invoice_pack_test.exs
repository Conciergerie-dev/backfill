# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.InvoicePackTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Policies.Error.{BalanceError, ConfigError, ValidationError}
  alias Backfill.Policies.InvoicePack
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.Item

  import Backfill.TenantsFixtures

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{"customer" => %{"name" => "Test Customer"}}
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    ar_id = Ecto.UUID.generate()
    revenue_id = Ecto.UUID.generate()
    shipping_income_id = Ecto.UUID.generate()
    tax_id = Ecto.UUID.generate()
    discount_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ar" => %{id: ar_id, code: nil},
        "revenue" => %{id: revenue_id, code: nil},
        "shipping_income" => %{id: shipping_income_id, code: nil},
        "tax" => %{id: tax_id, code: nil},
        "discount" => %{id: discount_id, code: nil}
      },
      ar_id: ar_id,
      revenue_id: revenue_id,
      shipping_income_id: shipping_income_id,
      tax_id: tax_id,
      discount_id: discount_id
    }
  end

  describe "execute/2" do
    test "transforms simple invoice into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = InvoicePack.execute(version, config)

      assert result.entry.status == :draft
      assert length(result.lines) == 2

      # Verify AR Debit
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.debit_amount == Decimal.new("100.00")

      # Verify Revenue Credit
      rev = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      assert rev.credit_amount == Decimal.new("100.00")
    end

    test "posts shipping lines to shipping income" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("113.00"),
          lines: [
            %{
              "description" => "Widget",
              "amount" => Decimal.new("100.00"),
              "line_type" => "product",
              "line_ref" => "item_1"
            },
            %{
              "description" => "Shipping",
              "amount" => Decimal.new("5.00"),
              "line_type" => "shipping",
              "line_ref" => "shipping_1"
            },
            %{
              "description" => "Sales tax",
              "amount" => Decimal.new("8.00"),
              "line_type" => "tax",
              "line_ref" => "tax_1"
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)

      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      shipping = Enum.find(result.lines, &(&1.account_id == config.shipping_income_id))
      tax = Enum.find(result.lines, &(&1.account_id == config.tax_id))

      assert ar.debit_amount == Decimal.new("113.00")
      assert revenue.credit_amount == Decimal.new("100.00")
      assert shipping.credit_amount == Decimal.new("5.00")
      assert tax.credit_amount == Decimal.new("8.00")
    end

    test "handles invoice with tax" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("110.00"),
          payload: %{
            "customer" => %{"name" => "Test Customer"}
          },
          lines: [
            # 5.6 normalized line format
            %{
              "description" => "Item",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Tax",
              "amount" => Decimal.new("10.00"),
              "line_type" => "tax",
              "line_ref" => "tax_1",
              "tax_code" => "CA_STANDARD",
              "taxable_amount" => Decimal.new("100.00"),
              "tax_details" => [
                %{
                  "jurisdiction_name" => "California",
                  "agency" => "CDTFA"
                }
              ]
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)

      assert length(result.lines) == 3

      # Verify Tax Credit
      tax = Enum.find(result.lines, &(&1.account_id == config.tax_id))
      assert tax.credit_amount == Decimal.new("10.00")
      assert tax.metadata["tax_code"] == "CA_STANDARD"
      assert tax.metadata["jurisdiction"] == "California"
      assert tax.metadata["agency"] == "CDTFA"
      assert tax.metadata["taxable_amount"] == "100.00"
    end

    test "handles canonical product invoice lines with tax" do
      config = valid_config()
      line_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          total_amount: Decimal.new("110.00"),
          lines: [
            %{
              "description" => "Product",
              "amount" => Decimal.new("100.00"),
              "line_type" => "product",
              "account_id" => line_account_id
            },
            %{
              "description" => "Tax",
              "amount" => Decimal.new("10.00"),
              "line_type" => "tax"
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)

      revenue = Enum.find(result.lines, &(&1.account_id == line_account_id))
      assert revenue.credit_amount == Decimal.new("100.00")

      tax = Enum.find(result.lines, &(&1.account_id == config.tax_id))
      assert tax.credit_amount == Decimal.new("10.00")
    end

    test "requires tax slot up front when invoice carries non-zero tax" do
      config = valid_config()
      config = Map.put(config, :account_map, Map.delete(config.account_map, "tax"))

      version =
        version_fixture(%{
          total_amount: Decimal.new("110.00"),
          lines: [
            %{
              "description" => "Item",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Tax",
              "amount" => Decimal.new("10.00"),
              "line_type" => "tax"
            }
          ]
        })

      assert_raise ConfigError, ~r/Missing required slot assignments: \["tax"\]/, fn ->
        InvoicePack.execute(version, config)
      end
    end

    test "does not require tax slot or post tax line for zero-tax exemption line" do
      config = valid_config()
      config = Map.put(config, :account_map, Map.delete(config.account_map, "tax"))

      version =
        version_fixture(%{
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "Item",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Tax evaluated as exempt",
              "amount" => Decimal.new("0.00"),
              "line_type" => "tax",
              "tax_exempt_reason" => "Resale certificate"
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)
      assert length(result.lines) == 2
      refute Enum.any?(result.lines, &(&1.memo == "Tax evaluated as exempt"))
    end

    test "handles invoice with discount line" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("90.00"),
          lines: [
            # 5.6 normalized line format
            %{
              "description" => "Item",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Discount",
              "amount" => Decimal.new("10.00"),
              "line_type" => "discount",
              "line_ref" => "discount_1"
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)

      # AR (90) + Discount (10) = Revenue (100)
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.debit_amount == Decimal.new("90.00")

      discount = Enum.find(result.lines, &(&1.account_id == config.discount_id))
      assert discount.debit_amount == Decimal.new("10.00")

      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      assert revenue.credit_amount == Decimal.new("100.00")
    end

    test "validates balance with rounding" do
      version_rounded =
        version_fixture(%{
          total_amount: Decimal.new("100.00"),
          lines: [
            # 5.6 normalized line format
            %{
              "description" => "Item 1",
              "amount" => Decimal.new("33.33"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Item 2",
              "amount" => Decimal.new("33.33"),
              "line_type" => "line_item"
            },
            %{
              "description" => "Item 3",
              "amount" => Decimal.new("33.34"),
              "line_type" => "line_item"
            }
          ]
        })

      assert {:ok, _result} = InvoicePack.execute(version_rounded, valid_config())
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        InvoicePack.execute(version, valid_config())
      end
    end

    test "raises BalanceError when debits != credits" do
      # AR = 100, Revenue = 90. Unbalanced.
      version =
        version_fixture(%{
          total_amount: Decimal.new("100.00"),
          lines: [
            # 5.6 normalized line format
            %{
              "description" => "Item",
              "amount" => Decimal.new("90.00"),
              "line_type" => "line_item"
            }
          ]
        })

      assert_raise BalanceError, ~r/Debits .* != Credits/, fn ->
        InvoicePack.execute(version, valid_config())
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = InvoicePack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - three-tier account resolution" do
    setup do
      tenant = tenant_fixture()

      {:ok, ar_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "AR",
            type: "asset",
            source_system: "manual",
            source_id: "ar_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, revenue_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Revenue",
            type: "income",
            source_system: "manual",
            source_id: "rev_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, product_revenue_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Product Revenue",
            type: "income",
            source_system: "manual",
            source_id: "prev_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, item} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-item-#{Ecto.UUID.generate()}",
          name: "Test Product",
          item_type: :service,
          is_sold: true,
          revenue_account_id: product_revenue_account.id
        })
        |> Ash.create(tenant: tenant.id)

      {:ok,
       tenant: tenant,
       ar_account: ar_account,
       revenue_account: revenue_account,
       product_revenue_account: product_revenue_account,
       item: item}
    end

    test "tier 1: uses explicit account_id from line", %{
      tenant: tenant,
      ar_account: ar_account,
      revenue_account: revenue_account
    } do
      explicit_revenue_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "Item with explicit account",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "account_id" => explicit_revenue_id
            }
          ]
        })

      config = %{
        account_map: %{
          "ar" => %{id: ar_account.id, code: nil},
          "revenue" => %{id: revenue_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = InvoicePack.execute(version, config)

      revenue_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert revenue_line.account_id == explicit_revenue_id
    end

    test "tier 2: uses product catalog account via product_id", %{
      tenant: tenant,
      ar_account: ar_account,
      revenue_account: revenue_account,
      product_revenue_account: product_revenue_account,
      item: item
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "Item with product",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "product_id" => item.id
            }
          ]
        })

      config = %{
        account_map: %{
          "ar" => %{id: ar_account.id, code: nil},
          "revenue" => %{id: revenue_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = InvoicePack.execute(version, config)

      revenue_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert revenue_line.account_id == product_revenue_account.id
    end

    test "tier 3: falls back to slot when no explicit or product account", %{
      tenant: tenant,
      ar_account: ar_account,
      revenue_account: revenue_account
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "Plain line",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            }
          ]
        })

      config = %{
        account_map: %{
          "ar" => %{id: ar_account.id, code: nil},
          "revenue" => %{id: revenue_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = InvoicePack.execute(version, config)

      revenue_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert revenue_line.account_id == revenue_account.id
    end

    test "mixed lines: each resolves independently", %{
      tenant: tenant,
      ar_account: ar_account,
      revenue_account: revenue_account,
      product_revenue_account: product_revenue_account,
      item: item
    } do
      explicit_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("300.00"),
          lines: [
            %{
              "description" => "Explicit account",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "account_id" => explicit_id
            },
            %{
              "description" => "Product lookup",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "product_id" => item.id
            },
            %{
              "description" => "Slot fallback",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            }
          ]
        })

      config = %{
        account_map: %{
          "ar" => %{id: ar_account.id, code: nil},
          "revenue" => %{id: revenue_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      {:ok, result} = InvoicePack.execute(version, config)

      credit_lines =
        result.lines
        |> Enum.filter(&(&1.credit_amount != nil))
        |> Enum.sort_by(& &1.line_number)

      assert length(credit_lines) == 3
      assert Enum.at(credit_lines, 0).account_id == explicit_id
      assert Enum.at(credit_lines, 1).account_id == product_revenue_account.id
      assert Enum.at(credit_lines, 2).account_id == revenue_account.id
    end

    test "raises ConfigError when no revenue slot and no line-level resolution", %{
      tenant: tenant,
      ar_account: ar_account
    } do
      version =
        version_fixture(%{
          tenant_id: tenant.id,
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "No account info",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item"
            }
          ]
        })

      config = %{
        account_map: %{
          "ar" => %{id: ar_account.id, code: nil}
        },
        tenant_id: tenant.id
      }

      assert_raise ConfigError, ~r/Could not resolve account/, fn ->
        InvoicePack.execute(version, config)
      end
    end
  end

  describe "fork: VAT at several rates" do
    test "posts revenue at HT and one tax credit per rate on the tax slot" do
      config = valid_config()

      version =
        version_fixture(%{
          currency: "EUR",
          total_amount: Decimal.new("32.50"),
          lines: [
            %{
              "description" => "Plat",
              "amount" => Decimal.new("18.18"),
              "line_type" => "line_item",
              "line_ref" => "l1"
            },
            %{
              "description" => "Vin",
              "amount" => Decimal.new("10.00"),
              "line_type" => "line_item",
              "line_ref" => "l2"
            },
            %{
              "description" => "TVA 10 %",
              "amount" => Decimal.new("1.82"),
              "line_type" => "tax",
              "tax_rate" => Decimal.new("10"),
              "taxable_amount" => Decimal.new("18.18"),
              "line_ref" => "t10"
            },
            %{
              "description" => "TVA 20 %",
              "amount" => Decimal.new("2.50"),
              "line_type" => "tax",
              "tax_rate" => Decimal.new("20"),
              "taxable_amount" => Decimal.new("10.00"),
              "line_ref" => "t20"
            }
          ]
        })

      assert {:ok, result} = InvoicePack.execute(version, config)

      debit = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert Decimal.equal?(debit.debit_amount, "32.50")

      revenue =
        result.lines
        |> Enum.filter(&(&1.account_id == config.revenue_id))
        |> Enum.map(& &1.credit_amount)
        |> Enum.sort(Decimal)

      assert revenue == [Decimal.new("10.00"), Decimal.new("18.18")]

      taxes = Enum.filter(result.lines, &(&1.account_id == config.tax_id))

      assert taxes |> Enum.map(& &1.credit_amount) |> Enum.sort(Decimal) ==
               [Decimal.new("1.82"), Decimal.new("2.50")]

      assert Enum.all?(taxes, &(&1.metadata not in [nil, %{}]))

      debits =
        result.lines
        |> Enum.map(&(&1.debit_amount || Decimal.new(0)))
        |> Enum.reduce(&Decimal.add/2)

      credits =
        result.lines
        |> Enum.map(&(&1.credit_amount || Decimal.new(0)))
        |> Enum.reduce(&Decimal.add/2)

      assert Decimal.equal?(debits, credits)
    end
  end
end
