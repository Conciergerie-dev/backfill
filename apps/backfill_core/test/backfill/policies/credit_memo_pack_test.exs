# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CreditMemoPackTest do
  use Backfill.DataCase, async: true
  alias Backfill.Policies.CreditMemoPack
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Backfill.Resources.CanonicalVersion

  defp version_fixture(attrs \\ %{}) do
    defaults = %{
      id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: Date.utc_today(),
      lines: nil,
      payload: %{
        "customer" => %{"name" => "Test Customer"},
        "invoice_id" => "inv_123",
        "applied_document_currency" => "USD"
      }
    }

    struct(CanonicalVersion, Map.merge(defaults, attrs))
  end

  defp valid_config do
    ar_id = Ecto.UUID.generate()
    revenue_id = Ecto.UUID.generate()
    shipping_income_id = Ecto.UUID.generate()
    tax_id = Ecto.UUID.generate()

    %{
      account_map: %{
        "ar" => %{id: ar_id, code: nil},
        "revenue" => %{id: revenue_id, code: nil},
        "shipping_income" => %{id: shipping_income_id, code: nil},
        "tax" => %{id: tax_id, code: nil}
      },
      ar_id: ar_id,
      revenue_id: revenue_id,
      shipping_income_id: shipping_income_id,
      tax_id: tax_id
    }
  end

  describe "execute/2" do
    test "transforms credit memo into balanced journal entry" do
      version = version_fixture()
      config = valid_config()

      assert {:ok, result} = CreditMemoPack.execute(version, config)

      assert result.entry.status == :draft
      assert result.entry.memo =~ "Credit Memo"
      assert result.entry.memo =~ "Test Customer"
      assert length(result.lines) == 2

      # Verify Revenue Debit (contra)
      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      assert revenue.debit_amount == Decimal.new("100.00")
      assert revenue.credit_amount == nil

      # Verify AR Credit (reduces receivable)
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.credit_amount == Decimal.new("100.00")
      assert ar.debit_amount == nil
    end

    test "allows same-currency or unapplied credits and rejects cross-currency application" do
      assert {:ok, _result} =
               CreditMemoPack.execute(
                 version_fixture(%{
                   payload: %{
                     "invoice_id" => "inv_123",
                     "applied_document_currency" => "USD"
                   }
                 }),
                 valid_config()
               )

      assert {:ok, _result} =
               CreditMemoPack.execute(
                 version_fixture(%{
                   payload: %{"applied_document_currency" => "EUR"}
                 }),
                 valid_config()
               )

      assert {:error, %{type: :cross_currency_credit_application_requires_settlement_workflow}} =
               CreditMemoPack.execute(
                 version_fixture(%{
                   payload: %{
                     "invoice_id" => "inv_123",
                     "applied_document_currency" => "EUR"
                   }
                 }),
                 valid_config()
               )

      assert {:error,
              %{type: :applied_document_currency_required, field: "applied_document_currency"}} =
               CreditMemoPack.execute(
                 version_fixture(%{payload: %{"invoice_id" => "inv_123"}}),
                 valid_config()
               )
    end

    test "handles credit memo with tax" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("110.00"),
          payload: %{
            "customer" => %{"name" => "Test"},
            "tax_amount" => "10.00"
          }
        })

      config = valid_config()
      {:ok, result} = CreditMemoPack.execute(version, config)

      assert length(result.lines) == 3

      # Revenue debit: 100
      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      assert revenue.debit_amount == Decimal.new("100.00")

      # Tax debit: 10
      tax = Enum.find(result.lines, &(&1.account_id == config.tax_id))
      assert tax.debit_amount == Decimal.new("10.00")

      # AR credit: 110
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar.credit_amount == Decimal.new("110.00")
    end

    test "reverses shipping lines against shipping income" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("105.00"),
          lines: [
            %{
              "description" => "Returned widget",
              "amount" => Decimal.new("100.00"),
              "line_type" => "product",
              "line_ref" => "item_1"
            },
            %{
              "description" => "Refunded shipping",
              "amount" => Decimal.new("5.00"),
              "line_type" => "shipping",
              "line_ref" => "shipping_1"
            }
          ]
        })

      config = valid_config()
      {:ok, result} = CreditMemoPack.execute(version, config)

      revenue = Enum.find(result.lines, &(&1.account_id == config.revenue_id))
      shipping = Enum.find(result.lines, &(&1.account_id == config.shipping_income_id))
      ar = Enum.find(result.lines, &(&1.account_id == config.ar_id))

      assert revenue.debit_amount == Decimal.new("100.00")
      assert shipping.debit_amount == Decimal.new("5.00")
      assert ar.credit_amount == Decimal.new("105.00")
    end

    test "handles credit memo with line items" do
      version =
        version_fixture(%{
          total_amount: Decimal.new("150.00"),
          lines: [
            # 5.6 normalized line format
            %{
              "description" => "Product A",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "line_ref" => "item_1"
            },
            %{
              "description" => "Service B",
              "amount" => Decimal.new("50.00"),
              "line_type" => "line_item",
              "line_ref" => "item_2"
            }
          ]
        })

      config = valid_config()
      {:ok, result} = CreditMemoPack.execute(version, config)

      # Should have 3 lines: 2 revenue debits + 1 AR credit
      assert length(result.lines) == 3

      revenue_lines = Enum.filter(result.lines, &(&1.account_id == config.revenue_id))
      assert length(revenue_lines) == 2

      total_revenue =
        revenue_lines
        |> Enum.map(&(&1.debit_amount || Decimal.new("0")))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add/2)

      assert Decimal.equal?(total_revenue, Decimal.new("150.00"))
    end

    test "uses explicit line account_id for revenue reversal lines" do
      config = valid_config()
      line_account_id = Ecto.UUID.generate()

      version =
        version_fixture(%{
          total_amount: Decimal.new("100.00"),
          lines: [
            %{
              "description" => "Returned service",
              "amount" => Decimal.new("100.00"),
              "line_type" => "line_item",
              "line_ref" => "cm_line_1",
              "account_id" => line_account_id
            }
          ]
        })

      {:ok, result} = CreditMemoPack.execute(version, config)

      revenue_line = Enum.find(result.lines, &(&1.debit_amount == Decimal.new("100.00")))
      assert revenue_line.account_id == line_account_id
      assert revenue_line.source_line_id == "cm_line_1"
    end

    test "includes invoice reference in dimensions" do
      version = version_fixture()
      config = valid_config()

      {:ok, result} = CreditMemoPack.execute(version, config)

      ar_line = Enum.find(result.lines, &(&1.account_id == config.ar_id))
      assert ar_line.dimensions == %{"invoice_id" => "inv_123"}
    end

    test "raises ValidationError for missing required fields" do
      version = version_fixture(%{currency: nil})

      assert_raise ValidationError, ~r/Missing required fields/, fn ->
        CreditMemoPack.execute(version, valid_config())
      end
    end

    test "raises ConfigError for missing slot assignments" do
      version = version_fixture()
      ar_id = Ecto.UUID.generate()
      config = %{account_map: %{"ar" => %{id: ar_id, code: nil}}}

      assert_raise ConfigError, ~r/Could not resolve account/, fn ->
        CreditMemoPack.execute(version, config)
      end
    end

    test "sets provenance on lines" do
      version = version_fixture()
      {:ok, result} = CreditMemoPack.execute(version, valid_config())

      assert Enum.all?(result.lines, fn line ->
               line.source_version_id == version.id
             end)
    end

    test "journal entry is always balanced" do
      version = version_fixture(%{total_amount: Decimal.new("999.99")})

      {:ok, result} = CreditMemoPack.execute(version, valid_config())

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
