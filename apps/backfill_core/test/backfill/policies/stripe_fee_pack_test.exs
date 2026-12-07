# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.StripeFeePackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.StripeFeePack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("29.00"),
      document_date: Date.utc_today(),
      payload: %{
        "fee_id" => "fee_123abc",
        "fee_type" => "processing"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    stripe_fees_id = Ecto.UUID.generate()
    stripe_clearing_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "stripe_fees" => %{id: stripe_fees_id, code: nil},
        "stripe_clearing" => %{id: stripe_clearing_id, code: nil}
      },
      stripe_fees_id: stripe_fees_id,
      stripe_clearing_id: stripe_clearing_id
    }
  end

  describe "execute/2" do
    test "transforms processing fee into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = StripeFeePack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Stripe Processing Fee"
      assert result.entry.memo =~ "fee_123abc"
      assert length(result.lines) == 2

      expense = Enum.find(result.lines, &(&1.account_id == config.stripe_fees_id))
      assert expense.debit_amount == Decimal.new("29.00")

      clearing = Enum.find(result.lines, &(&1.account_id == config.stripe_clearing_id))
      assert clearing.credit_amount == Decimal.new("29.00")
    end
  end

  describe "execute/2 - fee types" do
    test "handles subscription fee" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_sub", "fee_type" => "subscription"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Subscription Fee"
    end

    test "handles platform fee" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_plat", "fee_type" => "platform"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Platform Fee"
    end

    test "handles connect fee" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_connect", "fee_type" => "connect"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Connect Fee"
    end

    test "handles radar fee" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_radar", "fee_type" => "radar"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Radar Fee"
    end

    test "handles tax fee" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_tax", "fee_type" => "tax"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Tax Fee"
    end

    test "defaults to Processing for unknown fee type" do
      version =
        version_fixture(%{
          payload: %{"fee_id" => "fee_unknown", "fee_type" => "custom_fee"}
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Processing Fee"
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        StripeFeePack.execute(version, valid_config())
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        StripeFeePack.execute(version, valid_config())
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing stripe_fees account" do
      stripe_clearing_id = Ecto.UUID.generate()
      config = %{account_map: %{"stripe_clearing" => %{id: stripe_clearing_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*stripe_fees/, fn ->
        StripeFeePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing stripe_clearing account" do
      stripe_fees_id = Ecto.UUID.generate()
      config = %{account_map: %{"stripe_fees" => %{id: stripe_fees_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*stripe_clearing/, fn ->
        StripeFeePack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        StripeFeePack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes fee context in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "fee_id" => "fee_dim",
            "fee_type" => "processing"
          }
        })

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["fee_id"] == "fee_dim"
      assert line.dimensions["fee_type"] == "processing"
    end

    test "handles missing fee_id gracefully" do
      version = version_fixture(%{payload: %{}})

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      assert result.entry.memo =~ "Unknown"
    end
  end

  describe "execute/2 - decimal amounts" do
    test "handles small fee amounts" do
      version = version_fixture(%{total_amount: Decimal.new("0.30")})

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.debit_amount == Decimal.new("0.30")
    end

    test "handles large fee amounts" do
      version = version_fixture(%{total_amount: Decimal.new("1234.56")})

      {:ok, result} = StripeFeePack.execute(version, valid_config())

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.debit_amount == Decimal.new("1234.56")
    end
  end
end
