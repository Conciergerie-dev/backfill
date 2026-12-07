# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.AmazonSpApiSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "representative shipped order validates, canonicalizes, and posts a balanced receipt" do
    deposit_account_id = Ecto.UUID.generate()

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "123-1234567-1234567",
      "source_id" => "123-1234567-1234567",
      "source_system" => "amazon_sp_api",
      "document_number" => "SELLER-ORDER-1001",
      "status" => "closed",
      "currency" => "USD",
      "total_amount" => "123.00",
      "document_date" => "2026-06-01",
      "receipt_date" => "2026-06-01",
      "deposit_to_account_id" => deposit_account_id,
      "line_items" => [
        %{
          "line_ref" => "item-1",
          "line_type" => "product",
          "description" => "Widget",
          "quantity" => "1",
          "amount" => "100.00"
        },
        %{
          "line_ref" => "item-item-1-shipping-2",
          "line_type" => "shipping",
          "description" => "Amazon shipping",
          "quantity" => "1",
          "amount" => "10.00"
        },
        %{
          "line_ref" => "item-item-1-handling-3",
          "line_type" => "service",
          "description" => "Amazon handling",
          "quantity" => "1",
          "amount" => "5.00"
        },
        %{
          "line_ref" => "item-item-1-tax-4",
          "line_type" => "tax",
          "description" => "Amazon marketplace tax",
          "quantity" => "1",
          "amount" => "8.00"
        }
      ],
      "metadata" => %{
        "amazon_sp_api" => %{
          "provenance" => %{
            "objectId" => "123-1234567-1234567",
            "source" => "orders.poll",
            "marketplaceId" => "ATVPDKIKX0DER"
          }
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)

    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert canonical_map["source_system"] == "amazon_sp_api"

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

    cash = Enum.find(result.lines, &(&1.account_id == deposit_account_id))
    shipping = Enum.find(result.lines, &(&1.account_id == account_map["shipping_income"].id))
    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("123.00")
    assert credit_sum(result.lines, account_map["revenue"].id) == Decimal.new("105.00")
    assert shipping.credit_amount == Decimal.new("10.00")
    assert tax.credit_amount == Decimal.new("8.00")
    assert_balanced(result.lines)
  end

  test "discounted order posts a dedicated contra-revenue discount line and balances" do
    deposit_account_id = Ecto.UUID.generate()

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil},
      "discount" => %{id: Ecto.UUID.generate(), code: nil}
    }

    # Mirrors Amazon's migration-guide pricing example:
    # ITEM 25.00 + SHIPPING 5.00 + TAX 2.16 - DISCOUNT 3.00 = 29.16 grandTotal.
    payload = %{
      "receipt_id" => "123-7654321-7654321",
      "source_id" => "123-7654321-7654321",
      "source_system" => "amazon_sp_api",
      "document_number" => "SELLER-ORDER-2001",
      "status" => "closed",
      "currency" => "USD",
      "total_amount" => "29.16",
      "document_date" => "2026-06-01",
      "receipt_date" => "2026-06-01",
      "deposit_to_account_id" => deposit_account_id,
      "payment_method" => "CreditCard",
      "line_items" => [
        %{
          "line_ref" => "item-2",
          "line_type" => "product",
          "description" => "Discounted Widget",
          "quantity" => "1",
          "amount" => "25.00"
        },
        %{
          "line_ref" => "item-item-2-shipping-2",
          "line_type" => "shipping",
          "description" => "Amazon shipping",
          "quantity" => "1",
          "amount" => "5.00"
        },
        %{
          "line_ref" => "item-item-2-discount-3",
          "line_type" => "discount",
          "description" => "Amazon discount",
          "quantity" => "1",
          "amount" => "3.00"
        },
        %{
          "line_ref" => "item-item-2-tax-4",
          "line_type" => "tax",
          "description" => "Amazon marketplace tax",
          "quantity" => "1",
          "amount" => "2.16"
        }
      ],
      "metadata" => %{
        "amazon_sp_api" => %{
          "provenance" => %{
            "objectId" => "123-7654321-7654321",
            "source" => "orders.poll",
            "marketplaceId" => "ATVPDKIKX0DER"
          }
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)

    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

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

    cash = Enum.find(result.lines, &(&1.account_id == deposit_account_id))
    discount = Enum.find(result.lines, &(&1.account_id == account_map["discount"].id))
    shipping = Enum.find(result.lines, &(&1.account_id == account_map["shipping_income"].id))
    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("29.16")
    assert discount.debit_amount == Decimal.new("3.00")
    assert credit_sum(result.lines, account_map["revenue"].id) == Decimal.new("25.00")
    assert shipping.credit_amount == Decimal.new("5.00")
    assert tax.credit_amount == Decimal.new("2.16")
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
