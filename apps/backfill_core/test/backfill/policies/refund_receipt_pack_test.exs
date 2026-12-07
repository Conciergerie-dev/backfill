# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.RefundReceiptPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Policies.RefundReceiptPack
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("75.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "customer" => %{"name" => "Test Customer"},
        "reason" => "Product Return",
        "invoice_id" => "inv_123",
        "payment_id" => "pay_456",
        "original_payment_currency" => "USD"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    refund_expense_id = Ecto.UUID.generate()
    cash_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "refund_expense" => %{id: refund_expense_id, code: nil},
        "cash" => %{id: cash_id, code: nil}
      },
      refund_expense_id: refund_expense_id,
      cash_id: cash_id
    }
  end

  describe "execute/2" do
    test "transforms refund receipt into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = RefundReceiptPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Product Return"
      assert result.entry.memo =~ "Test Customer"
      assert length(result.lines) == 2

      # Verify Refund Expense Debit
      expense = Enum.find(result.lines, &(&1.account_id == config.refund_expense_id))
      assert expense.debit_amount == Decimal.new("75.00")
      assert expense.credit_amount == nil

      # Verify Cash Credit
      cash = Enum.find(result.lines, &(&1.account_id == config.cash_id))
      assert cash.credit_amount == Decimal.new("75.00")
      assert cash.debit_amount == nil
    end

    test "rejects a refund in a currency different from the original payment" do
      version =
        version_fixture(%{
          payload: %{
            "payment_id" => "pay_456",
            "original_payment_currency" => "EUR"
          }
        })

      assert {:error, %{type: :cross_currency_credit_application_requires_settlement_workflow}} =
               RefundReceiptPack.execute(version, valid_config())
    end

    test "uses default reason when not provided" do
      version = version_fixture(%{payload: %{"customer" => %{"name" => "Test"}}})

      {:ok, result} = RefundReceiptPack.execute(version, valid_config())

      assert result.entry.memo =~ "Refund"
    end

    test "credits the configured deposit account without requiring the cash slot" do
      deposit_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "customer" => %{"name" => "Test"},
            "deposit_to_account_id" => deposit_account_id
          }
        })

      config = %{
        account_map: %{
          "refund_expense" => %{id: Ecto.UUID.generate(), code: nil}
        }
      }

      assert {:ok, result} = RefundReceiptPack.execute(version, config)
      cash_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert cash_line.account_id == deposit_account_id
    end

    test "includes invoice and payment references in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = RefundReceiptPack.execute(version, config)

      expense_line = Enum.find(result.lines, &(&1.account_id == config.refund_expense_id))
      assert expense_line.dimensions == %{"invoice_id" => "inv_123", "payment_id" => "pay_456"}
    end

    test "handles refund without references" do
      version = version_fixture(%{payload: %{"customer" => %{"name" => "Test"}}})
      config = valid_config()

      {:ok, result} = RefundReceiptPack.execute(version, config)

      expense_line = Enum.find(result.lines, &(&1.account_id == config.refund_expense_id))
      assert expense_line.dimensions == %{}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        RefundReceiptPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      cash_id = Ecto.UUID.generate()
      config = %{account_map: %{"cash" => %{id: cash_id, code: nil}}}

      assert_raise ConfigError, ~r/Missing required slot assignments.*refund_expense/, fn ->
        RefundReceiptPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = RefundReceiptPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("543.21")})

      {:ok, result} = RefundReceiptPack.execute(version, valid_config())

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
