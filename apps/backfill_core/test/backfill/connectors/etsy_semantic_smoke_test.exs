# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.EtsySemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.RefundReceipt, as: CanonicalRefundReceipt
  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.RefundReceiptPack
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "Etsy sales receipt transform output validates, canonicalizes, posts, and balances" do
    clearing_account_id = Ecto.UUID.generate()

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "1001",
      "source_id" => "1001",
      "source_system" => "etsy",
      "document_number" => "1001",
      "status" => "paid",
      "currency" => "USD",
      "total_amount" => "113.00",
      "receipt_date" => "2026-01-15",
      "deposit_to_account_id" => clearing_account_id,
      "line_items" => [
        %{
          "line_ref" => "2001",
          "line_type" => "product",
          "description" => "Handmade ledger",
          "amount" => "90.00",
          "quantity" => "2",
          "unit_amount" => "50.00",
          "discount_amount" => "10.00",
          "metadata" => %{"etsy" => %{"transactionId" => "2001"}}
        },
        %{
          "line_ref" => "shipping",
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "10.00"
        },
        %{
          "line_ref" => "gift_wrap",
          "line_type" => "shipping",
          "description" => "Gift wrap",
          "amount" => "5.00"
        },
        %{
          "line_ref" => "sales_tax",
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "8.00"
        }
      ],
      "metadata" => %{
        "etsy" => %{
          "provenance" => %{
            "objectId" => "1001",
            "objectType" => "receipt",
            "providerAccountId" => "12345678",
            "source" => "receipts.poll"
          }
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)

    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert Enum.map(canonical_map["lines"], & &1["line_type"]) == [
             "product",
             "shipping",
             "shipping",
             "tax"
           ]

    version = canonical_version("sales_receipt", canonical, canonical_map)

    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})

    cash = Enum.find(result.lines, &(&1.account_id == clearing_account_id))

    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("113.00")
    assert credit_sum(result.lines, account_map["revenue"].id) == Decimal.new("90.00")

    # Shipping income carries both the shipping line and the gift-wrap line.
    assert credit_sum(result.lines, account_map["shipping_income"].id) ==
             Decimal.new("15.00")

    assert tax.credit_amount == Decimal.new("8.00")
    assert_balanced(result.lines)
  end

  test "Etsy refund receipt transform output validates, canonicalizes, posts, and balances" do
    account_map = %{
      "refund_expense" => %{id: Ecto.UUID.generate(), code: nil},
      "cash" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "refund_id" => "4001",
      "source_id" => "4001",
      "source_system" => "etsy",
      "document_number" => "4001",
      "status" => "succeeded",
      "currency" => "USD",
      "total_amount" => "25.00",
      "payment_id" => "3001",
      "original_payment_currency" => "USD",
      "reason" => "REFUND",
      "refund_date" => "2026-01-15T13:01:40Z",
      "line_items" => [
        %{
          "line_ref" => "4101",
          "line_type" => "product",
          "description" => "REFUND",
          "amount" => "25.00",
          "quantity" => "1",
          "metadata" => %{"etsy" => %{"transactionId" => "2001"}}
        }
      ],
      "metadata" => %{
        "etsy" => %{
          "provenance" => %{
            "objectId" => "4001",
            "objectType" => "payment_adjustment",
            "providerAccountId" => "12345678",
            "source" => "refunds.poll"
          }
        }
      }
    }

    assert {:ok, validated} = RefundReceiptPayload.validate(payload)

    canonical = CanonicalRefundReceipt.from_payload(validated)
    canonical_map = CanonicalRefundReceipt.to_map(canonical)
    version = canonical_version("refund_receipt", canonical, canonical_map)

    assert {:ok, result} = RefundReceiptPack.execute(version, %{account_map: account_map})

    expense =
      Enum.find(result.lines, &(&1.account_id == account_map["refund_expense"].id))

    cash = Enum.find(result.lines, &(&1.account_id == account_map["cash"].id))

    assert expense.debit_amount == Decimal.new("25.00")
    assert cash.credit_amount == Decimal.new("25.00")
    assert_balanced(result.lines)
  end

  defp canonical_version(document_type, canonical, canonical_map) do
    struct(CanonicalVersion, %{
      id: Ecto.UUID.generate(),
      document_type: document_type,
      source_id: canonical.source_id,
      currency: canonical.currency,
      total_amount: canonical.total_amount,
      document_date: canonical.document_date,
      lines: canonical_map["lines"],
      payload: canonical_map
    })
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
