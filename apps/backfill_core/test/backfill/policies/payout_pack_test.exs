# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PayoutPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.PayoutPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("1000.00"),
      document_date: Date.utc_today(),
      payload: %{"payout_id" => "po_123abc"}
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    bank_id = Ecto.UUID.generate()
    stripe_clearing_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "bank" => %{id: bank_id, code: nil},
        "stripe_clearing" => %{id: stripe_clearing_id, code: nil}
      },
      bank_id: bank_id,
      stripe_clearing_id: stripe_clearing_id
    }
  end

  describe "execute/2" do
    test "transforms payout into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = PayoutPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Stripe Payout"
      assert result.entry.memo =~ "po_123abc"
      assert length(result.lines) == 2

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.debit_amount == Decimal.new("1000.00")
      assert bank.memo == "Bank Deposit from Stripe"

      clearing = Enum.find(result.lines, &(&1.account_id == config.stripe_clearing_id))
      assert clearing.credit_amount == Decimal.new("1000.00")
      assert clearing.memo == "Stripe Clearing"
    end

    test "handles large payout amounts" do
      version = version_fixture(%{total_amount: Decimal.new("50000.00")})

      assert {:ok, result} = PayoutPack.execute(version, valid_config())

      bank = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert bank.debit_amount == Decimal.new("50000.00")
    end

    test "uses document_date for entry_date" do
      version = version_fixture(%{document_date: ~D[2024-06-15]})

      {:ok, result} = PayoutPack.execute(version, valid_config())

      assert result.entry.entry_date == ~D[2024-06-15]
    end

    test "falls back to recorded_at when document_date is nil" do
      version =
        version_fixture(%{
          document_date: nil,
          recorded_at: ~U[2024-07-20 10:00:00Z]
        })

      {:ok, result} = PayoutPack.execute(version, valid_config())

      assert result.entry.entry_date == ~D[2024-07-20]
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        PayoutPack.execute(version, valid_config())
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        PayoutPack.execute(version, valid_config())
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing bank account" do
      stripe_clearing_id = Ecto.UUID.generate()
      config = %{account_map: %{"stripe_clearing" => %{id: stripe_clearing_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*bank/, fn ->
        PayoutPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing stripe_clearing account" do
      bank_id = Ecto.UUID.generate()
      config = %{account_map: %{"bank" => %{id: bank_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*stripe_clearing/, fn ->
        PayoutPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        PayoutPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      {:ok, result} = PayoutPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes payout_id in dimensions" do
      version = version_fixture(%{payload: %{"payout_id" => "po_xyz789"}})

      {:ok, result} = PayoutPack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["payout_id"] == "po_xyz789"
    end

    test "handles missing payout_id gracefully" do
      version = version_fixture(%{payload: %{}})

      {:ok, result} = PayoutPack.execute(version, valid_config())

      assert result.entry.memo =~ "Unknown"
    end
  end
end
