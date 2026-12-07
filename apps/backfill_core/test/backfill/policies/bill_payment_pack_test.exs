# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BillPaymentPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.BillPaymentPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("500.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "vendor" => %{"name" => "Acme Supplies"},
        "vendor_id" => "vendor_123",
        "bill_id" => "bill_456",
        "payment_method" => "Check"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    ap_id = Ecto.UUID.generate()
    cash_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ap" => %{id: ap_id, code: nil},
        "cash" => %{id: cash_id, code: nil}
      },
      ap_id: ap_id,
      cash_id: cash_id
    }
  end

  describe "execute/2" do
    test "pending and void payments never produce posting lines" do
      for status <- ["pending", :pending, "void", :void] do
        version = %CanonicalVersion{payload: %{"status" => status}}
        assert {:ok, :no_lines} = BillPaymentPack.execute(version, %{})
      end
    end

    test "transforms bill payment into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = BillPaymentPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Check"
      assert result.entry.memo =~ "Acme Supplies"
      assert length(result.lines) == 2

      # Verify AP Debit (reduces liability)
      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap.debit_amount == Decimal.new("500.00")
      assert ap.credit_amount == nil

      # Verify Cash Credit
      cash = Enum.find(result.lines, &(&1.account_id == config.cash_id))
      assert cash.credit_amount == Decimal.new("500.00")
      assert cash.debit_amount == nil
    end

    test "uses the exact payload payment account UUID instead of the cash slot" do
      payment_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "vendor_id" => "vendor_123",
            "bill_id" => "bill_456",
            "payment_method" => "ACH",
            "payment_account_id" => payment_account_id
          }
        })

      config = valid_config()
      assert {:ok, result} = BillPaymentPack.execute(version, config)

      assert Enum.any?(result.lines, fn line ->
               line.account_id == payment_account_id and
                 line.credit_amount == Decimal.new("500.00")
             end)

      refute Enum.any?(result.lines, &(&1.account_id == config.cash_id))
    end

    test "includes vendor and bill references in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = BillPaymentPack.execute(version, config)

      ap_line = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap_line.dimensions == %{"vendor_id" => "vendor_123", "bill_id" => "bill_456"}
    end

    test "handles payment without references" do
      version = version_fixture(%{payload: %{"vendor" => %{"name" => "Test"}}})
      config = valid_config()

      {:ok, result} = BillPaymentPack.execute(version, config)

      ap_line = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap_line.dimensions == %{}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        BillPaymentPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      ap_id = Ecto.UUID.generate()
      config = %{account_map: %{"ap" => %{id: ap_id, code: nil}}}

      assert_raise ConfigError, ~r/Missing required slot assignments.*cash/, fn ->
        BillPaymentPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = BillPaymentPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("999.99")})

      {:ok, result} = BillPaymentPack.execute(version, valid_config())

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
end
