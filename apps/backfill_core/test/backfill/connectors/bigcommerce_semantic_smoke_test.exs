# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.BigCommerceSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.RefundReceipt, as: CanonicalRefundReceipt
  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.RefundReceiptPack
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "BigCommerce sales receipt validates, canonicalizes, posts typed lines, and balances" do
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
      "source_system" => "bigcommerce",
      "document_number" => "1001",
      "status" => "paid",
      "currency" => "USD",
      "total_amount" => "123.00",
      "document_date" => "2026-05-22",
      "receipt_date" => "2026-05-22",
      "deposit_to_account_id" => clearing_account_id,
      "line_items" => [
        %{
          "line_ref" => "2001",
          "line_type" => "product",
          "description" => "Test Widget",
          "amount" => "100.00"
        },
        %{
          "line_ref" => "shipping-1001",
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "10.00"
        },
        %{
          "line_ref" => "handling-1001",
          "line_type" => "service",
          "description" => "Handling",
          "amount" => "5.00",
          "metadata" => %{
            "component_type" => "handling",
            "source_line_type" => "handling"
          }
        },
        %{
          "line_ref" => "tax-1001",
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "8.00"
        }
      ],
      "metadata" => %{
        "bigcommerce" => %{
          "provenance" => %{
            "storeHash" => "abc123",
            "objectType" => "order",
            "objectId" => "1001"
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
             "service",
             "tax"
           ]

    version = canonical_version("sales_receipt", canonical, canonical_map)

    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})

    cash = Enum.find(result.lines, &(&1.account_id == clearing_account_id))
    shipping = Enum.find(result.lines, &(&1.account_id == account_map["shipping_income"].id))
    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("123.00")
    assert credit_sum(result.lines, account_map["revenue"].id) == Decimal.new("105.00")
    assert shipping.credit_amount == Decimal.new("10.00")
    assert tax.credit_amount == Decimal.new("8.00")
    assert_balanced(result.lines)
  end

  test "BigCommerce refund receipt validates, canonicalizes, executes its pack, and balances" do
    account_map = %{
      "refund_expense" => %{id: Ecto.UUID.generate(), code: nil},
      "cash" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "refund_id" => "7001",
      "source_id" => "7001",
      "source_system" => "bigcommerce",
      "document_number" => "7001",
      "status" => "succeeded",
      "reason" => "Synthetic return",
      "currency" => "USD",
      "total_amount" => "25.00",
      "document_date" => "2026-05-23",
      "refund_date" => "2026-05-23T10:00:00Z",
      "line_items" => [
        %{
          "line_ref" => "7101",
          "line_type" => "product",
          "description" => "Test Widget",
          "amount" => "20.00"
        },
        %{
          "line_ref" => "7201",
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "3.00"
        },
        %{
          "line_ref" => "tax-7001",
          "line_type" => "tax",
          "description" => "Refunded sales tax",
          "amount" => "2.00"
        }
      ],
      "metadata" => %{
        "bigcommerce" => %{
          "provenance" => %{
            "storeHash" => "abc123",
            "objectType" => "refund",
            "objectId" => "7001"
          }
        }
      }
    }

    assert {:ok, validated} = RefundReceiptPayload.validate(payload)

    canonical = CanonicalRefundReceipt.from_payload(validated)
    canonical_map = CanonicalRefundReceipt.to_map(canonical)

    assert Enum.map(canonical_map["lines"], & &1["line_type"]) == [
             "product",
             "shipping",
             "tax"
           ]

    version = canonical_version("refund_receipt", canonical, canonical_map)

    assert {:ok, result} = RefundReceiptPack.execute(version, %{account_map: account_map})

    refund_expense =
      Enum.find(result.lines, &(&1.account_id == account_map["refund_expense"].id))

    cash = Enum.find(result.lines, &(&1.account_id == account_map["cash"].id))

    assert refund_expense.debit_amount == Decimal.new("25.00")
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
