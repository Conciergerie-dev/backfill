# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PayoutReversalPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.PayoutReversalPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("1000.00"),
      document_date: Date.utc_today(),
      payload: %{
        "payout_id" => "po_rev_123",
        "original_payout_id" => "po_123abc",
        "failure_code" => "insufficient_funds"
      }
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
    test "transforms payout reversal into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = PayoutReversalPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Payout Reversal"
      assert result.entry.memo =~ "po_rev_123"
      assert length(result.lines) == 2

      # Reversal: clearing is debited, bank is credited (opposite of payout)
      clearing = Enum.find(result.lines, &(&1.account_id == config.stripe_clearing_id))
      assert clearing.debit_amount == Decimal.new("1000.00")

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.credit_amount == Decimal.new("1000.00")
    end

    test "includes original payout reference in memo" do
      version = version_fixture()

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      assert result.entry.memo =~ "Original: po_123abc"
    end

    test "includes failure code in memo" do
      version = version_fixture()

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      assert result.entry.memo =~ "Reason: insufficient_funds"
    end
  end

  describe "execute/2 - failure scenarios" do
    test "handles bank account closed reversal" do
      version =
        version_fixture(%{
          payload: %{
            "payout_id" => "po_rev_456",
            "original_payout_id" => "po_456",
            "failure_code" => "account_closed",
            "failure_message" => "Bank account has been closed"
          }
        })

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      assert result.entry.memo =~ "account_closed"
    end

    test "handles ACH return reversal" do
      version =
        version_fixture(%{
          payload: %{
            "payout_id" => "po_rev_789",
            "failure_code" => "could_not_process"
          }
        })

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      assert result.entry.memo =~ "could_not_process"
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        PayoutReversalPack.execute(version, valid_config())
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        PayoutReversalPack.execute(version, valid_config())
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing bank account" do
      stripe_clearing_id = Ecto.UUID.generate()
      config = %{account_map: %{"stripe_clearing" => %{id: stripe_clearing_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*bank/, fn ->
        PayoutReversalPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing stripe_clearing account" do
      bank_id = Ecto.UUID.generate()
      config = %{account_map: %{"bank" => %{id: bank_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*stripe_clearing/, fn ->
        PayoutReversalPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        PayoutReversalPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes all reversal context in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "payout_id" => "po_rev_dim",
            "original_payout_id" => "po_orig",
            "failure_code" => "insufficient_funds",
            "failure_message" => "Not enough balance"
          }
        })

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["payout_id"] == "po_rev_dim"
      assert line.dimensions["original_payout_id"] == "po_orig"
      assert line.dimensions["failure_code"] == "insufficient_funds"
      assert line.dimensions["failure_message"] == "Not enough balance"
    end

    test "handles missing optional dimension fields" do
      version = version_fixture(%{payload: %{"payout_id" => "po_simple"}})

      {:ok, result} = PayoutReversalPack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["payout_id"] == "po_simple"
      refute Map.has_key?(line.dimensions, "failure_code")
    end
  end
end
