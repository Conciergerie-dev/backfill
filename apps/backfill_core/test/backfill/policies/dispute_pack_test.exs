# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.DisputePackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.DisputePack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      payload: %{
        "dispute_id" => "dp_123abc",
        "charge_id" => "ch_xyz789",
        "reason" => "fraudulent",
        "status" => "lost"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    dispute_expense_id = Ecto.UUID.generate()
    stripe_clearing_id = Ecto.UUID.generate()
    ar_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "dispute_expense" => %{id: dispute_expense_id, code: nil},
        "stripe_clearing" => %{id: stripe_clearing_id, code: nil},
        "ar" => %{id: ar_id, code: nil}
      },
      dispute_expense_id: dispute_expense_id,
      stripe_clearing_id: stripe_clearing_id,
      ar_id: ar_id
    }
  end

  describe "execute/2 - lost disputes" do
    test "transforms lost dispute into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = DisputePack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Stripe Dispute"
      assert result.entry.memo =~ "dp_123abc"
      assert result.entry.memo =~ "fraudulent"
      assert length(result.lines) == 2

      expense = Enum.find(result.lines, &(&1.account_id == config.dispute_expense_id))
      assert expense.debit_amount == Decimal.new("100.00")

      clearing = Enum.find(result.lines, &(&1.account_id == config.stripe_clearing_id))
      assert clearing.credit_amount == Decimal.new("100.00")
    end

    test "expenses dispute with pending status" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_pending",
            "reason" => "product_not_received",
            "status" => "pending"
          }
        })

      config = valid_config()
      {:ok, result} = DisputePack.execute(version, config)

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.account_id == config.dispute_expense_id
    end
  end

  describe "execute/2 - won disputes" do
    test "uses AR account for won dispute when available" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_won",
            "reason" => "fraudulent",
            "status" => "won"
          }
        })

      config = valid_config()
      {:ok, result} = DisputePack.execute(version, config)

      ar = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert ar.account_id == config.ar_id
    end

    test "uses AR account for warning_closed status" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_warning",
            "status" => "warning_closed"
          }
        })

      config = valid_config()
      {:ok, result} = DisputePack.execute(version, config)

      ar = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert ar.account_id == config.ar_id
    end

    test "falls back to dispute_expense when AR not configured" do
      dispute_expense_id = Ecto.UUID.generate()
      stripe_clearing_id = Ecto.UUID.generate()

      config = %{
        account_map: %{
          "dispute_expense" => %{id: dispute_expense_id, code: nil},
          "stripe_clearing" => %{id: stripe_clearing_id, code: nil}
        },
        dispute_expense_id: dispute_expense_id,
        stripe_clearing_id: stripe_clearing_id
      }

      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_won_no_ar",
            "status" => "won"
          }
        })

      {:ok, result} = DisputePack.execute(version, config)

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.account_id == dispute_expense_id
    end
  end

  describe "execute/2 - dispute reasons" do
    test "includes reason in memo" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_reason",
            "reason" => "duplicate",
            "status" => "lost"
          }
        })

      {:ok, result} = DisputePack.execute(version, valid_config())

      assert result.entry.memo =~ "duplicate"
    end

    test "handles missing reason" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_no_reason",
            "status" => "lost"
          }
        })

      {:ok, result} = DisputePack.execute(version, valid_config())

      assert result.entry.memo =~ "dispute"
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        DisputePack.execute(version, valid_config())
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        DisputePack.execute(version, valid_config())
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing dispute_expense account" do
      stripe_clearing_id = Ecto.UUID.generate()

      config = %{
        account_map: %{
          "stripe_clearing" => %{id: stripe_clearing_id, code: nil}
        }
      }

      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*dispute_expense/, fn ->
        DisputePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing stripe_clearing account" do
      dispute_expense_id = Ecto.UUID.generate()

      config = %{
        account_map: %{
          "dispute_expense" => %{id: dispute_expense_id, code: nil}
        }
      }

      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*stripe_clearing/, fn ->
        DisputePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        DisputePack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      {:ok, result} = DisputePack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes dispute context in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "dispute_id" => "dp_dim",
            "charge_id" => "ch_dim",
            "reason" => "fraudulent"
          }
        })

      {:ok, result} = DisputePack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["dispute_id"] == "dp_dim"
      assert line.dimensions["charge_id"] == "ch_dim"
      assert line.dimensions["dispute_reason"] == "fraudulent"
    end

    test "handles missing optional dimension fields" do
      version =
        version_fixture(%{
          payload: %{"dispute_id" => "dp_simple"}
        })

      {:ok, result} = DisputePack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["dispute_id"] == "dp_simple"
      refute Map.has_key?(line.dimensions, "charge_id")
    end
  end
end
