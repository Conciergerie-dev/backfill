# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.VendorCreditPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Policies.VendorCreditPack
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "vendor" => %{"name" => "Acme Supplies"},
        "vendor_id" => "vendor_123",
        "bill_id" => "bill_456",
        "applied_document_currency" => "USD"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    ap_id = Ecto.UUID.generate()
    expense_id = Ecto.UUID.generate()
    shipping_cost_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ap" => %{id: ap_id, code: nil},
        "expense" => %{id: expense_id, code: nil},
        "shipping_cost" => %{id: shipping_cost_id, code: nil}
      },
      ap_id: ap_id,
      expense_id: expense_id,
      shipping_cost_id: shipping_cost_id
    }
  end

  describe "execute/2" do
    test "transforms vendor credit into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = VendorCreditPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Vendor Credit"
      assert result.entry.memo =~ "Acme Supplies"
      assert length(result.lines) == 2

      # Verify AP Debit (reduces liability)
      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap.debit_amount == Decimal.new("100.00")
      assert ap.credit_amount == nil

      # Verify Expense Credit (reduces expense)
      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      assert expense.credit_amount == Decimal.new("100.00")
      assert expense.debit_amount == nil
    end

    test "rejects cross-currency vendor credit applications explicitly" do
      version =
        version_fixture(%{
          payload: %{
            "bill_id" => "bill_456",
            "applied_document_currency" => "EUR"
          }
        })

      assert {:error, %{type: :cross_currency_credit_application_requires_settlement_workflow}} =
               VendorCreditPack.execute(version, valid_config())
    end

    test "reverses shipping lines against shipping cost" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("105.00"),
          lines: [
            %{
              description: "Returned supplies",
              amount: "100.00",
              line_type: "expense",
              id: Ecto.UUID.generate()
            },
            %{
              description: "Freight credit",
              amount: "5.00",
              line_type: "shipping",
              id: Ecto.UUID.generate()
            }
          ]
        })

      {:ok, result} = VendorCreditPack.execute(version, config)

      ap = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      expense = Enum.find(result.lines, &(&1.account_id == config.expense_id))
      shipping = Enum.find(result.lines, &(&1.account_id == config.shipping_cost_id))

      assert ap.debit_amount == Decimal.new("105.00")
      assert expense.credit_amount == Decimal.new("100.00")
      assert shipping.credit_amount == Decimal.new("5.00")
    end

    test "handles vendor credit with line items" do
      config = valid_config()

      version =
        version_fixture(%{
          total_amount: Decimal.new("150.00"),
          lines: [
            %{
              description: "Returned Supplies",
              amount: "100.00",
              line_type: "expense",
              id: Ecto.UUID.generate()
            },
            %{
              description: "Price Adjustment",
              amount: "50.00",
              line_type: "expense",
              id: Ecto.UUID.generate()
            }
          ]
        })

      {:ok, result} = VendorCreditPack.execute(version, config)

      # Should have 3 lines: 1 AP debit + 2 expense credits
      assert length(result.lines) == 3

      expense_lines = Enum.filter(result.lines, &(&1.account_id == config.expense_id))
      assert length(expense_lines) == 2

      total_expense_credits =
        expense_lines
        |> Enum.map(&(&1.credit_amount || Decimal.new("0")))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)

      assert Decimal.equal?(total_expense_credits, Decimal.new("150.00"))
    end

    test "uses explicit line account_id for expense credit lines" do
      config = valid_config()
      line_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              description: "Returned supplies",
              amount: "100.00",
              line_type: "product",
              line_ref: "vc_line_1",
              account_id: line_account_id
            }
          ]
        })

      {:ok, result} = VendorCreditPack.execute(version, config)

      expense_line = Enum.find(result.lines, &(&1.credit_amount == Decimal.new("100.00")))
      assert expense_line.account_id == line_account_id
      assert expense_line.source_line_id == "vc_line_1"
    end

    test "includes vendor and bill references in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = VendorCreditPack.execute(version, config)

      ap_line = Enum.find(result.lines, &(&1.account_id == config.ap_id))
      assert ap_line.dimensions == %{"vendor_id" => "vendor_123", "bill_id" => "bill_456"}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        VendorCreditPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      ap_id = Ecto.UUID.generate()
      config = %{account_map: %{"ap" => %{id: ap_id, code: nil}}}

      assert_raise ConfigError, ~r/Could not resolve account/, fn ->
        VendorCreditPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = VendorCreditPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("543.21")})

      {:ok, result} = VendorCreditPack.execute(version, valid_config())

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
