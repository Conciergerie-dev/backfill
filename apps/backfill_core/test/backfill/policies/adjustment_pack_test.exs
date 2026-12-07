# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AdjustmentPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.AdjustmentPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      payload: %{
        "adjustment_type" => "write_off",
        "adjustment_id" => "ADJ-001",
        "reason" => "Uncollectible"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp write_off_config do
    bad_debt_expense_id = Ecto.UUID.generate()
    ar_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "bad_debt_expense" => %{id: bad_debt_expense_id, code: nil},
        "ar" => %{id: ar_id, code: nil}
      },
      bad_debt_expense_id: bad_debt_expense_id,
      ar_id: ar_id
    }
  end

  defp ar_adjustment_config do
    ar_adjustment_id = Ecto.UUID.generate()
    ar_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ar_adjustment" => %{id: ar_adjustment_id, code: nil},
        "ar" => %{id: ar_id, code: nil}
      },
      ar_adjustment_id: ar_adjustment_id,
      ar_id: ar_id
    }
  end

  defp ap_adjustment_config do
    ap_adjustment_id = Ecto.UUID.generate()
    ap_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ap_adjustment" => %{id: ap_adjustment_id, code: nil},
        "ap" => %{id: ap_id, code: nil}
      },
      ap_adjustment_id: ap_adjustment_id,
      ap_id: ap_id
    }
  end

  defp reclassification_config do
    source_account_id = Ecto.UUID.generate()
    target_account_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "source_account" => %{id: source_account_id, code: nil},
        "target_account" => %{id: target_account_id, code: nil}
      },
      source_account_id: source_account_id,
      target_account_id: target_account_id
    }
  end

  describe "execute/2 - write_off adjustments" do
    test "transforms write_off into balanced journal entry" do
      version = version_fixture()
      config = write_off_config()

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "ADJ-001"
      assert result.entry.memo =~ "write_off"
      assert length(result.lines) == 2

      expense = Enum.find(result.lines, &(&1.account_id == config.bad_debt_expense_id))
      assert expense.debit_amount == Decimal.new("100.00")

      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.credit_amount == Decimal.new("100.00")
    end
  end

  describe "execute/2 - ar_adjustment" do
    test "transforms ar_adjustment into balanced journal entry" do
      version =
        version_fixture(%{
          payload: %{
            "adjustment_type" => "ar_adjustment",
            "adjustment_id" => "ADJ-002",
            "reason" => "Invoice correction"
          }
        })

      config = ar_adjustment_config()

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      assert result.entry.memo =~ "ar_adjustment"

      adj = Enum.find(result.lines, &(&1.account_id == config.ar_adjustment_id))
      assert adj.debit_amount == Decimal.new("100.00")

      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.credit_amount == Decimal.new("100.00")
    end
  end

  describe "execute/2 - ap_adjustment" do
    test "transforms ap_adjustment into balanced journal entry" do
      version =
        version_fixture(%{
          payload: %{
            "adjustment_type" => "ap_adjustment",
            "adjustment_id" => "ADJ-003",
            "reason" => "Bill correction"
          }
        })

      config = ap_adjustment_config()

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap.debit_amount == Decimal.new("100.00")

      adj = Enum.find(result.lines, &(&1.account_id == config.ap_adjustment_id))
      assert adj.credit_amount == Decimal.new("100.00")
    end
  end

  describe "execute/2 - reclassification" do
    test "transforms reclassification into balanced journal entry" do
      version =
        version_fixture(%{
          payload: %{
            "adjustment_type" => "reclassification",
            "adjustment_id" => "ADJ-004",
            "reason" => "Expense category correction"
          }
        })

      config = reclassification_config()

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      target = Enum.find(result.lines, &(&1.account_id == config.target_account_id))
      assert target.debit_amount == Decimal.new("100.00")

      source = Enum.find(result.lines, &(&1.account_id == config.source_account_id))
      assert source.credit_amount == Decimal.new("100.00")
    end
  end

  describe "execute/2 - negative amounts" do
    test "swaps debit/credit for negative amounts" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("-50.00"),
          payload: %{
            "adjustment_type" => "write_off",
            "adjustment_id" => "ADJ-005",
            "reason" => "Reversal"
          }
        })

      config = write_off_config()

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      # For negative write_off, AR is debited (restored) and expense is credited
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.debit_amount == Decimal.new("50.00")

      expense = Enum.find(result.lines, &(&1.account_id == config.bad_debt_expense_id))
      assert expense.credit_amount == Decimal.new("50.00")
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})
      config = write_off_config()

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        AdjustmentPack.execute(version, config)
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})
      config = write_off_config()

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        AdjustmentPack.execute(version, config)
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing required accounts" do
      bad_debt_expense_id = Ecto.UUID.generate()

      config = %{
        account_map: %{
          "bad_debt_expense" => %{id: bad_debt_expense_id, code: nil}
        }
      }

      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*ar/, fn ->
        AdjustmentPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        AdjustmentPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      config = write_off_config()
      {:ok, result} = AdjustmentPack.execute(version, config)

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes adjustment context in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "adjustment_type" => "write_off",
            "adjustment_id" => "ADJ-006",
            "reference_id" => "INV-123",
            "reason" => "Customer bankrupt"
          }
        })

      config = write_off_config()
      {:ok, result} = AdjustmentPack.execute(version, config)

      line = hd(result.lines)
      assert line.dimensions["adjustment_id"] == "ADJ-006"
      assert line.dimensions["reference_id"] == "INV-123"
      assert line.dimensions["reason"] == "Customer bankrupt"
    end
  end

  describe "execute/2 - fallback type" do
    test "uses general type when adjustment_type not specified" do
      version =
        version_fixture(%{
          payload: %{"adjustment_id" => "ADJ-007"}
        })

      adjustment_id = Ecto.UUID.generate()
      clearing_id = Ecto.UUID.generate()

      config = %{
        account_map: %{
          "adjustment" => %{id: adjustment_id, code: nil},
          "clearing" => %{id: clearing_id, code: nil}
        },
        adjustment_id: adjustment_id,
        clearing_id: clearing_id
      }

      assert {:ok, result} = AdjustmentPack.execute(version, config)

      adj = Enum.find(result.lines, &(&1.account_id == config.adjustment_id))
      assert adj.debit_amount == Decimal.new("100.00")

      clearing = Enum.find(result.lines, &(&1.account_id == config.clearing_id))
      assert clearing.credit_amount == Decimal.new("100.00")
    end
  end
end
