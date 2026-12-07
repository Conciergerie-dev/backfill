# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.WixCommerceSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.RefundReceipt, as: CanonicalRefundReceipt
  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.RefundReceiptPack
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "Wix sale validates, uses an account UUID, canonicalizes typed lines, and balances" do
    clearing_account_id = Ecto.UUID.generate()

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "order-1",
      "source_id" => "order-1",
      "source_system" => "wix",
      "document_number" => "1001",
      "status" => "paid",
      "currency" => "USD",
      "total_amount" => "123.00",
      "document_date" => "2026-05-22",
      "receipt_date" => "2026-05-22",
      "deposit_to_account_id" => clearing_account_id,
      "line_items" => sale_lines(),
      "metadata" => %{
        "wix" => %{
          "provenance" => %{
            "providerAccountId" => Ecto.UUID.generate(),
            "objectType" => "order",
            "objectId" => "order-1"
          }
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert canonical.deposit_to_account_id == clearing_account_id
    assert {:ok, _} = Ecto.UUID.cast(canonical.deposit_to_account_id)

    assert Enum.map(canonical_map["lines"], & &1["line_type"]) == [
             "product",
             "shipping",
             "service",
             "tax"
           ]

    version = canonical_version("sales_receipt", canonical, canonical_map)
    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})

    cash = Enum.find(result.lines, &(&1.account_id == clearing_account_id))
    tax = Enum.find(result.lines, &(&1.account_id == account_map["tax"].id))

    assert cash.debit_amount == Decimal.new("123.00")
    assert tax.credit_amount == Decimal.new("8.00")
    assert_balanced(result.lines)
  end

  test "Wix full refund validates, canonicalizes the cloned lines, and balances" do
    account_map = %{
      "refund_expense" => %{id: Ecto.UUID.generate(), code: nil},
      "cash" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "refund_id" => "refund-1",
      "source_id" => "refund-1",
      "source_system" => "wix",
      "document_number" => "refund-1",
      "status" => "succeeded",
      "currency" => "USD",
      "total_amount" => "123.00",
      "document_date" => "2026-05-23",
      "refund_date" => "2026-05-23T10:00:00Z",
      "line_items" => sale_lines(),
      "metadata" => %{
        "wix" => %{
          "provenance" => %{
            "providerAccountId" => Ecto.UUID.generate(),
            "objectType" => "refund",
            "objectId" => "refund-1"
          }
        }
      }
    }

    assert {:ok, validated} = RefundReceiptPayload.validate(payload)
    canonical = CanonicalRefundReceipt.from_payload(validated)
    canonical_map = CanonicalRefundReceipt.to_map(canonical)
    version = canonical_version("refund_receipt", canonical, canonical_map)

    assert Enum.map(canonical_map["lines"], & &1["line_type"]) == [
             "product",
             "shipping",
             "service",
             "tax"
           ]

    assert {:ok, result} = RefundReceiptPack.execute(version, %{account_map: account_map})
    assert_balanced(result.lines)
  end

  defp sale_lines do
    [
      %{
        "line_ref" => "line-1",
        "line_type" => "product",
        "description" => "Synthetic Widget",
        "amount" => "100.00"
      },
      %{
        "line_ref" => "shipping-order-1",
        "line_type" => "shipping",
        "description" => "Shipping",
        "amount" => "10.00"
      },
      %{
        "line_ref" => "handling",
        "line_type" => "service",
        "description" => "Handling",
        "amount" => "5.00",
        "metadata" => %{"component_type" => "fee", "source_line_type" => "fee"}
      },
      %{
        "line_ref" => "tax-order-1",
        "line_type" => "tax",
        "description" => "Sales tax",
        "amount" => "8.00"
      }
    ]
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

  defp assert_balanced(lines) do
    debits =
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.debit_amount || Decimal.new(0)))

    credits =
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.credit_amount || Decimal.new(0)))

    assert Decimal.equal?(debits, credits)
  end
end
