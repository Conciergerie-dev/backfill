# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BankTransactionPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.BankTransactionPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      payload: %{"transaction_type" => "expense", "description" => "Office Supplies"}
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    bank_id = Ecto.UUID.generate()
    expense_id = Ecto.UUID.generate()
    revenue_id = Ecto.UUID.generate()
    credit_card_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "bank" => %{id: bank_id, code: nil},
        "expense" => %{id: expense_id, code: nil},
        "revenue" => %{id: revenue_id, code: nil},
        "credit_card" => %{id: credit_card_id, code: nil}
      },
      bank_id: bank_id,
      expense_id: expense_id,
      revenue_id: revenue_id,
      credit_card_id: credit_card_id
    }
  end

  describe "execute/2 - deposit transactions" do
    test "transforms deposit into balanced journal entry" do
      version =
        version_fixture(%{
          payload: %{"transaction_type" => "deposit", "description" => "Customer Payment"}
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Deposit"
      assert length(result.lines) == 2

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.debit_amount == Decimal.new("100.00")

      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      assert revenue.credit_amount == Decimal.new("100.00")
    end

    test "allows income_account override" do
      override_income_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "deposit",
            "description" => "Interest",
            "revenue_account_id" => override_income_id
          }
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      revenue = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert revenue.account_id == override_income_id
    end
  end

  describe "execute/2 - expense transactions" do
    test "transforms expense into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Expense"

      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      assert expense.debit_amount == Decimal.new("100.00")

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.credit_amount == Decimal.new("100.00")
    end

    test "allows expense_account override" do
      override_expense_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "expense",
            "description" => "Travel",
            "expense_account_id" => override_expense_id
          }
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.account_id == override_expense_id
    end
  end

  describe "execute/2 - transfer transactions" do
    test "transforms transfer_in into balanced journal entry" do
      transfer_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "transfer_in",
            "description" => "Transfer from Savings",
            "transfer_account_id" => transfer_account_id
          }
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "Transfer In"

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.debit_amount == Decimal.new("100.00")

      source = Enum.find(result.lines, &(&1.account_id == transfer_account_id))
      assert source.credit_amount == Decimal.new("100.00")
    end

    test "transforms transfer_out into balanced journal entry" do
      transfer_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "transfer_out",
            "description" => "Transfer to Savings",
            "transfer_account_id" => transfer_account_id
          }
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "Transfer Out"

      dest = Enum.find(result.lines, &(&1.account_id == transfer_account_id))
      assert dest.debit_amount == Decimal.new("100.00")

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.credit_amount == Decimal.new("100.00")
    end
  end

  describe "execute/2 - bank fee transactions" do
    test "transforms bank_fee into balanced journal entry" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("25.00"),
          payload: %{"transaction_type" => "bank_fee", "description" => "Monthly Service Fee"}
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "Bank Fee"

      expense = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert expense.debit_amount == Decimal.new("25.00")

      bank = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert bank.credit_amount == Decimal.new("25.00")
    end
  end

  describe "execute/2 - refund transactions" do
    test "transforms refund into balanced journal entry" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("50.00"),
          payload: %{"transaction_type" => "refund", "description" => "Vendor Refund"}
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "Refund"

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.debit_amount == Decimal.new("50.00")

      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      assert expense.credit_amount == Decimal.new("50.00")
    end
  end

  describe "execute/2 - credit card transactions" do
    test "transforms credit_card_charge into balanced journal entry" do
      version =
        version_fixture(%{
          payload: %{"transaction_type" => "credit_card_charge", "description" => "Amazon"}
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "Credit Card"

      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      assert expense.debit_amount == Decimal.new("100.00")

      cc = Enum.find(result.lines, &(&1.account_id == config.credit_card_id))
      assert cc.credit_amount == Decimal.new("100.00")
    end

    test "transforms credit_card_payment into balanced journal entry" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("500.00"),
          payload: %{"transaction_type" => "credit_card_payment", "description" => "CC Payment"}
        })

      config = valid_config()
      assert {:ok, result} = BankTransactionPack.execute(version, config)

      assert result.entry.memo =~ "CC Payment"

      cc = Enum.find(result.lines, &(&1.account_id == config.credit_card_id))
      assert cc.debit_amount == Decimal.new("500.00")

      bank = Enum.find(result.lines, &(&1.account_id == config.bank_id))
      assert bank.credit_amount == Decimal.new("500.00")
    end
  end

  describe "execute/2 - validation" do
    test "raises ValidationError for missing transaction_type" do
      version = version_fixture(%{payload: %{"description" => "No type"}})
      config = valid_config()

      assert_raise ValidationError, ~r/Missing transaction_type/, fn ->
        BankTransactionPack.execute(version, config)
      end
    end

    test "raises ValidationError for invalid transaction_type" do
      version = version_fixture(%{payload: %{"transaction_type" => "unknown_type"}})
      config = valid_config()

      assert_raise ValidationError, ~r/Invalid transaction_type/, fn ->
        BankTransactionPack.execute(version, config)
      end
    end
  end

  describe "execute/2 - configuration" do
    test "raises ConfigError for missing bank slot on expense" do
      expense_id = Ecto.UUID.generate()
      config = %{account_map: %{"expense" => %{id: expense_id, code: nil}}}
      version = version_fixture()

      assert_raise ConfigError, ~r/Missing required slot assignments.*bank/, fn ->
        BankTransactionPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing credit_card slot on credit_card_charge" do
      expense_id = Ecto.UUID.generate()
      config = %{account_map: %{"expense" => %{id: expense_id, code: nil}}}

      version =
        version_fixture(%{payload: %{"transaction_type" => "credit_card_charge"}})

      assert_raise ConfigError, ~r/Missing required slot assignments.*credit_card/, fn ->
        BankTransactionPack.execute(version, config)
      end
    end

    test "raises ConfigError for missing account_map" do
      version = version_fixture()

      assert_raise ConfigError, ~r/missing account_map/, fn ->
        BankTransactionPack.execute(version, %{})
      end
    end
  end

  describe "execute/2 - provenance" do
    test "sets source_version_id on all lines" do
      version = version_fixture()
      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end
  end

  describe "execute/2 - dimensions" do
    test "includes merchant and category in dimensions" do
      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "expense",
            "description" => "Coffee",
            "merchant" => "Starbucks",
            "category" => "Meals",
            "external_id" => "txn_123"
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      line = hd(result.lines)
      assert line.dimensions["merchant"] == "Starbucks"
      assert line.dimensions["category"] == "Meals"
      assert line.dimensions["bank_transaction_id"] == "txn_123"
    end
  end

  describe "execute/2 - bank account GL account override" do
    test "uses bank_account_gl_account_id for checking account (bank slot)" do
      linked_gl_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "expense",
            "description" => "Office Supplies",
            "bank_account_gl_account_id" => linked_gl_account_id,
            "bank_account_type" => "checking"
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      # The bank line should use the linked GL account, not the slot-based one
      bank_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert bank_line.account_id == linked_gl_account_id
      refute bank_line.account_id == config.bank_id
    end

    test "uses bank_account_gl_account_id for credit card (credit_card slot)" do
      linked_gl_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "credit_card_charge",
            "description" => "Amazon Purchase",
            "bank_account_gl_account_id" => linked_gl_account_id,
            "bank_account_type" => "credit_card"
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      # The credit card line should use the linked GL account
      cc_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert cc_line.account_id == linked_gl_account_id
      refute cc_line.account_id == config.credit_card_id
    end

    test "credit_card_charge works without global credit_card slot if GL account is linked" do
      linked_gl_account_id = Ecto.UUID.generate()
      expense_id = Ecto.UUID.generate()

      # Config without credit_card slot - would normally fail
      config = %{
        account_map: %{
          "expense" => %{id: expense_id, code: nil}
        }
      }

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "credit_card_charge",
            "description" => "Amazon Purchase",
            "bank_account_gl_account_id" => linked_gl_account_id,
            "bank_account_type" => "credit_card"
          }
        })

      # Should succeed because the linked GL account provides the credit_card
      {:ok, result} = BankTransactionPack.execute(version, config)

      cc_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert cc_line.account_id == linked_gl_account_id
    end

    test "falls back to slot when no bank_account_gl_account_id provided" do
      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "expense",
            "description" => "Office Supplies"
            # No bank_account_gl_account_id
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      # Should use the slot-based bank account
      bank_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert bank_line.account_id == config.bank_id
    end

    test "falls back to slot when bank_account_gl_account_id is empty string" do
      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "expense",
            "description" => "Office Supplies",
            "bank_account_gl_account_id" => "",
            "bank_account_type" => "checking"
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      # Should use the slot-based bank account
      bank_line = Enum.find(result.lines, &(&1.credit_amount != nil))
      assert bank_line.account_id == config.bank_id
    end

    test "savings account uses bank slot override" do
      linked_gl_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          payload: %{
            "transaction_type" => "deposit",
            "description" => "Interest",
            "bank_account_gl_account_id" => linked_gl_account_id,
            "bank_account_type" => "savings"
          }
        })

      config = valid_config()
      {:ok, result} = BankTransactionPack.execute(version, config)

      # Savings should override the bank slot
      bank_line = Enum.find(result.lines, &(&1.debit_amount != nil))
      assert bank_line.account_id == linked_gl_account_id
    end
  end
end
