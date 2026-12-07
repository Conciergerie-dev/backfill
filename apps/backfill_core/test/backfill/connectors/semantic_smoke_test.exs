# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "sales receipt payload validates, canonicalizes, posts shipping, and balances" do
    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "woo_order_1001",
      "source_system" => "woocommerce",
      "currency" => "USD",
      "total_amount" => "123.00",
      "receipt_date" => "2026-07-07",
      "line_items" => [
        %{
          "line_ref" => "item_1",
          "line_type" => "product",
          "description" => "Widget",
          "amount" => "100.00"
        },
        %{
          "line_ref" => "shipping_1",
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "10.00"
        },
        %{
          "line_ref" => "fee_1",
          "line_type" => "service",
          "description" => "Marketplace fee",
          "amount" => "5.00",
          "metadata" => %{"component_type" => "fee", "source_line_type" => "fee"}
        },
        %{
          "line_ref" => "tax_1",
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "8.00"
        }
      ],
      "metadata" => %{"connector" => "semantic_smoke"}
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)

    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert Enum.map(canonical_map["lines"], & &1["line_type"]) == [
             "product",
             "shipping",
             "service",
             "tax"
           ]

    version =
      struct(CanonicalVersion, %{
        id: Ecto.UUID.generate(),
        document_type: "sales_receipt",
        source_id: canonical.source_id,
        currency: canonical.currency,
        total_amount: canonical.total_amount,
        document_date: canonical.document_date,
        lines: canonical_map["lines"],
        payload: canonical_map
      })

    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})

    cash = Enum.find(result.lines, &(&1.account_id == account_map["cash"].id))
    shipping = Enum.find(result.lines, &(&1.account_id == account_map["shipping_income"].id))
    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("123.00")
    assert credit_sum(result.lines, account_map["revenue"].id) == Decimal.new("105.00")
    assert shipping.credit_amount == Decimal.new("10.00")
    assert tax.credit_amount == Decimal.new("8.00")
    assert_balanced(result.lines)
  end

  defp credit_sum(lines, account_id) do
    lines
    |> Enum.filter(&(&1.account_id == account_id))
    |> Enum.map(&(&1.credit_amount || Decimal.new(0)))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp assert_balanced(lines) do
    debits =
      lines
      |> Enum.map(&(&1.debit_amount || Decimal.new(0)))
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    credits =
      lines
      |> Enum.map(&(&1.credit_amount || Decimal.new(0)))
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    assert Decimal.equal?(debits, credits),
           "expected debits #{Decimal.to_string(debits)} to equal credits #{Decimal.to_string(credits)}"
  end
end
