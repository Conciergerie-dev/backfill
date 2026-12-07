# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.DepositPackTest do
  use Backfill.DataCase, async: false
  alias Backfill.Domains.Ledger
  alias Backfill.Policies.DepositPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion
  import Backfill.TenantsFixtures

  defp version_fixture(attrs) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("500.00"),
      document_date: Date.utc_today(),
      payload: %{
        "deposit_date" => Date.to_iso8601(Date.utc_today()),
        "deposit_to_account_id" => nil,
        "memo" => "Weekly deposit",
        "line_items" => []
      }
    }

    merged = Map.merge(defaults, attrs)

    # Allow overriding nested payload keys
    if Map.has_key?(attrs, :payload) do
      struct(CanonicalVersion, merged)
    else
      struct(CanonicalVersion, merged)
    end
  end

  defp config_with_accounts(cash_account_id) do
    %{
      account_map: %{
        "cash" => %{id: cash_account_id, code: nil}
      }
    }
  end

  describe "execute/2 - other lines create balanced JE" do
    setup do
      tenant = tenant_fixture()

      {:ok, bank_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Checking Account",
            type: "asset",
            sub_type: "bank",
            source_system: "manual",
            source_id: "dep_bank_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, income_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Interest Income",
            type: "revenue",
            source_system: "manual",
            source_id: "dep_income_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, equity_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Owner Contribution",
            type: "equity",
            source_system: "manual",
            source_id: "dep_equity_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok,
       tenant: tenant,
       bank_account: bank_account,
       income_account: income_account,
       equity_account: equity_account}
    end

    test "single other line creates balanced JE (debit bank, credit income)", %{
      bank_account: bank_account,
      income_account: income_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "description" => "Interest earned",
                "amount" => "50.00",
                "line_ref" => "line_1"
              }
            ]
          }
        })

      config = config_with_accounts(bank_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      assert result.entry.memo =~ "Interest earned"
      assert result.entry.status == :draft

      assert length(result.lines) == 2

      credit_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert credit_line.account_id == income_account.id
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("50.00"))
      assert credit_line.debit_amount == nil

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == bank_account.id
      assert Decimal.equal?(debit_line.debit_amount, Decimal.new("50.00"))
      assert debit_line.credit_amount == nil
    end

    test "multiple other lines produce correct multi-line JE", %{
      bank_account: bank_account,
      income_account: income_account,
      equity_account: equity_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "description" => "Interest",
                "amount" => "25.00",
                "line_ref" => "line_1"
              },
              %{
                "source_document_type" => "other",
                "account_id" => equity_account.id,
                "description" => "Owner contribution",
                "amount" => "1000.00",
                "line_ref" => "line_2"
              }
            ]
          }
        })

      config = config_with_accounts(bank_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      # 2 credit lines + 1 debit line = 3 lines
      assert length(result.lines) == 3

      credit_lines = Enum.filter(result.lines, &(&1.credit_amount != nil))
      assert length(credit_lines) == 2

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert Decimal.equal?(debit_line.debit_amount, Decimal.new("1025.00"))
      assert debit_line.account_id == bank_account.id

      # Verify balance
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
      assert Decimal.equal?(total_debits, Decimal.new("1025.00"))
    end
  end

  describe "execute/2 - payment/sales_receipt lines are skipped" do
    setup do
      tenant = tenant_fixture()

      {:ok, bank_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Checking",
            type: "asset",
            sub_type: "bank",
            source_system: "manual",
            source_id: "dep_skip_bank_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, income_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Income",
            type: "revenue",
            source_system: "manual",
            source_id: "dep_skip_income_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, bank_account: bank_account, income_account: income_account}
    end

    test "payment and sales_receipt lines are excluded from JE", %{
      bank_account: bank_account,
      income_account: income_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "payment",
                "source_document_id" => Ecto.UUID.generate(),
                "description" => "Customer payment",
                "amount" => "200.00"
              },
              %{
                "source_document_type" => "sales_receipt",
                "source_document_id" => Ecto.UUID.generate(),
                "description" => "Sales receipt",
                "amount" => "150.00"
              },
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "description" => "Interest",
                "amount" => "25.00",
                "line_ref" => "line_3"
              }
            ]
          }
        })

      config = config_with_accounts(bank_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      # Only the "other" line should produce JE lines (1 credit + 1 debit)
      assert length(result.lines) == 2

      credit_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert credit_line.account_id == income_account.id
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("25.00"))
    end

    test "deposit with no other lines returns :no_lines", %{
      bank_account: bank_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "payment",
                "source_document_id" => Ecto.UUID.generate(),
                "description" => "Customer payment",
                "amount" => "500.00"
              },
              %{
                "source_document_type" => "sales_receipt",
                "source_document_id" => Ecto.UUID.generate(),
                "description" => "Cash sale",
                "amount" => "300.00"
              }
            ]
          }
        })

      config = config_with_accounts(bank_account.id)

      assert {:ok, :no_lines} = DepositPack.execute(version, config)
    end

    test "deposit with empty line_items returns :no_lines", %{
      bank_account: bank_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => []
          }
        })

      config = config_with_accounts(bank_account.id)

      assert {:ok, :no_lines} = DepositPack.execute(version, config)
    end
  end

  describe "execute/2 - validation errors" do
    test "raises ValidationError for missing account_id on other line" do
      bank_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => nil,
                "description" => "Missing account",
                "amount" => "50.00"
              }
            ]
          }
        })

      config = config_with_accounts(bank_id)

      assert_raise ValidationError, ~r/Missing account_id posting account on other lines/, fn ->
        DepositPack.execute(version, config)
      end
    end

    test "raises ValidationError for empty account_id on other line" do
      bank_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => "",
                "description" => "Empty account",
                "amount" => "50.00"
              }
            ]
          }
        })

      config = config_with_accounts(bank_id)

      assert_raise ValidationError, ~r/Missing account_id posting account on other lines/, fn ->
        DepositPack.execute(version, config)
      end
    end
  end

  describe "execute/2 - configuration errors" do
    test "raises ConfigError for missing cash slot" do
      config = %{account_map: %{}}

      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => Ecto.UUID.generate(),
                "amount" => "50.00"
              }
            ]
          }
        })

      assert_raise ConfigError, ~r/Missing required slot assignments.*cash/, fn ->
        DepositPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => Ecto.UUID.generate(),
                "amount" => "50.00"
              }
            ]
          }
        })

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        DepositPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - deposit account resolution" do
    setup do
      tenant = tenant_fixture()

      {:ok, bank_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Primary Checking",
            type: "asset",
            sub_type: "bank",
            source_system: "manual",
            source_id: "dep_resolve_bank_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, fallback_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash Fallback",
            type: "asset",
            source_system: "manual",
            source_id: "dep_resolve_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, income_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Income",
            type: "revenue",
            source_system: "manual",
            source_id: "dep_resolve_income_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok,
       tenant: tenant,
       bank_account: bank_account,
       fallback_account: fallback_account,
       income_account: income_account}
    end

    test "uses deposit_to_account_id from payload when present", %{
      bank_account: bank_account,
      fallback_account: fallback_account,
      income_account: income_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "description" => "Interest",
                "amount" => "50.00",
                "line_ref" => "line_1"
              }
            ]
          }
        })

      config = config_with_accounts(fallback_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == bank_account.id
    end

    test "falls back to cash slot when deposit_to_account_id missing", %{
      fallback_account: fallback_account,
      income_account: income_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_date" => "2025-03-15",
            "deposit_to_account_id" => nil,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "description" => "Interest",
                "amount" => "50.00",
                "line_ref" => "line_1"
              }
            ]
          }
        })

      config = config_with_accounts(fallback_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      debit_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert debit_line.account_id == fallback_account.id
    end
  end

  describe "execute/2 - provenance" do
    setup do
      tenant = tenant_fixture()

      {:ok, bank_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Bank",
            type: "asset",
            source_system: "manual",
            source_id: "dep_prov_bank_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, income_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Income",
            type: "revenue",
            source_system: "manual",
            source_id: "dep_prov_income_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, bank_account: bank_account, income_account: income_account}
    end

    test "sets source_version_id on all lines", %{
      bank_account: bank_account,
      income_account: income_account
    } do
      version =
        version_fixture(%{
          payload: %{
            "deposit_to_account_id" => bank_account.id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => income_account.id,
                "amount" => "100.00",
                "line_ref" => "line_1"
              }
            ]
          }
        })

      config = config_with_accounts(bank_account.id)

      {:ok, result} = DepositPack.execute(version, config)

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end
end
