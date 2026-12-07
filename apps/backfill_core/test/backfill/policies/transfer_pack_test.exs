# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.TransferPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.TransferPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("500.00"),
      document_date: Date.utc_today(),
      payload: %{
        "transfer_id" => "tr_123abc",
        "destination" => "acct_seller123",
        "source_transaction" => "ch_xyz789"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    platform_clearing_id = Ecto.UUID.generate()
    connected_payable_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "platform_clearing" => %{id: platform_clearing_id, code: nil},
        "connected_payable" => %{id: connected_payable_id, code: nil}
      },
      platform_clearing_id: platform_clearing_id,
      connected_payable_id: connected_payable_id
    }
  end

  describe "execute/2" do
    test "transforms transfer into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = TransferPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Stripe Transfer"
      assert result.entry.memo =~ "tr_123abc"
      assert result.entry.memo =~ "acct_seller123"
      assert length(result.lines) == 2

      clearing = Enum.find(result.lines, &(&1.account_id == config.platform_clearing_id))
      assert clearing.debit_amount == Decimal.new("500.00")

      payable = Enum.find(result.lines, &(&1.account_id == config.connected_payable_id))
      assert payable.credit_amount == Decimal.new("500.00")
    end

    test "handles marketplace payout scenario" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("85.00"),
          payload: %{
            "transfer_id" => "tr_marketplace",
            "destination" => "acct_vendor456",
            "source_transaction" => "pi_order123"
          }
        })

      config = valid_config()
      {:ok, result} = TransferPack.execute(version, config)

      assert result.entry.memo =~ "acct_vendor456"

      clearing = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert clearing.debit_amount == Decimal.new("85.00")
    end

    test "handles platform fee distribution" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("15.00"),
          payload: %{
            "transfer_id" => "tr_fee_share",
            "destination" => "acct_partner789"
          }
        })

      config = valid_config()
      {:ok, result} = TransferPack.execute(version, config)

      payable = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert payable.credit_amount == Decimal.new("15.00")
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing currency" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields.*currency/, fn ->
        TransferPack.execute(version, valid_config())
      end
    end

    test "raises ValidationError for missing total_amount" do
      version = version_fixture(%{total_amount: nil})

      assert_raise ValidationError, ~r/Missing required fields.*total_amount/, fn ->
        TransferPack.execute(version, valid_config())
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing platform_clearing account" do
      connected_payable_id = Ecto.UUID.generate()
      config = %{account_map: %{"connected_payable" => %{id: connected_payable_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*platform_clearing/, fn ->
        TransferPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing connected_payable account" do
      platform_clearing_id = Ecto.UUID.generate()
      config = %{account_map: %{"platform_clearing" => %{id: platform_clearing_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*connected_payable/, fn ->
        TransferPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        TransferPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      {:ok, result} = TransferPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes transfer context in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "transfer_id" => "tr_dim",
            "destination" => "acct_dim",
            "source_transaction" => "ch_dim"
          }
        })

      {:ok, result} = TransferPack.execute(version, valid_config())

      line = hd(result.lines)
      assert line.dimensions["transfer_id"] == "tr_dim"
      assert line.dimensions["connected_account_id"] == "acct_dim"
      assert line.dimensions["source_transaction"] == "ch_dim"
    end

    test "handles missing transfer_id gracefully" do
      version = version_fixture(%{payload: %{}})

      {:ok, result} = TransferPack.execute(version, valid_config())

      assert result.entry.memo =~ "Unknown"
    end

    test "handles missing destination gracefully" do
      version = version_fixture(%{payload: %{"transfer_id" => "tr_no_dest"}})

      {:ok, result} = TransferPack.execute(version, valid_config())

      assert result.entry.memo =~ "connected_account"
    end
  end

  describe "execute/2 - decimal amounts" do
    test "handles small transfer amounts" do
      version = version_fixture(%{total_amount: Decimal.new("1.50")})

      {:ok, result} = TransferPack.execute(version, valid_config())

      clearing = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert clearing.debit_amount == Decimal.new("1.50")
    end

    test "handles large transfer amounts" do
      version = version_fixture(%{total_amount: Decimal.new("99999.99")})

      {:ok, result} = TransferPack.execute(version, valid_config())

      payable = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert payable.credit_amount == Decimal.new("99999.99")
    end
  end

  describe "execute/2 - entry date" do
    test "uses document_date for entry_date" do
      version = version_fixture(%{document_date: ~D[2024-08-15]})

      {:ok, result} = TransferPack.execute(version, valid_config())

      assert result.entry.entry_date == ~D[2024-08-15]
    end

    test "falls back to recorded_at when document_date is nil" do
      version =
        version_fixture(%{
          document_date: nil,
          recorded_at: ~U[2024-09-20 14:30:00Z]
        })

      {:ok, result} = TransferPack.execute(version, valid_config())

      assert result.entry.entry_date == ~D[2024-09-20]
    end
  end
end
