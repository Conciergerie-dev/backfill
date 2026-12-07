# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PaymentPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Policies.PaymentPack
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("500.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "customer" => %{"name" => "Test Customer"},
        "payment_method" => "Credit Card",
        "invoice_id" => "inv_123"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    cash_id = Ecto.UUID.generate()
    ar_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "cash" => %{id: cash_id, code: nil},
        "ar" => %{id: ar_id, code: nil}
      },
      cash_id: cash_id,
      ar_id: ar_id
    }
  end

  describe "execute/2" do
    test "pending and void payments never produce posting lines" do
      for status <- ["pending", :pending, "void", :void] do
        version = %CanonicalVersion{payload: %{"status" => status}}
        assert {:ok, :no_lines} = PaymentPack.execute(version, %{})
      end
    end

    test "transforms payment into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = PaymentPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Credit Card"
      assert result.entry.memo =~ "Test Customer"
      assert length(result.lines) == 2

      # Verify Cash Debit
      cash = Enum.find(result.lines, &(&1.account_id == config.cash_id))
      assert cash.debit_amount == Decimal.new("500.00")
      assert cash.credit_amount == nil

      # Verify AR Credit
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.credit_amount == Decimal.new("500.00")
      assert ar.debit_amount == nil
    end

    test "includes invoice reference in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = PaymentPack.execute(version, config)

      cash_line = Enum.find(result.lines, &(&1.account_id == config.cash_id))
      assert cash_line.dimensions == %{"invoice_id" => "inv_123"}
    end

    test "handles payment without invoice reference" do
      version = version_fixture(%{payload: %{"customer" => %{"name" => "Test"}}})
      config = valid_config()

      {:ok, result} = PaymentPack.execute(version, config)

      cash_line = Enum.find(result.lines, &(&1.account_id == config.cash_id))
      assert cash_line.dimensions == %{}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        PaymentPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      config = %{account_map: %{"cash" => %{id: Ecto.UUID.generate(), code: nil}}}

      assert_raise ConfigError, ~r/Missing required slot assignments.*ar/, fn ->
        PaymentPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = PaymentPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("1234.56")})

      {:ok, result} = PaymentPack.execute(version, valid_config())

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
