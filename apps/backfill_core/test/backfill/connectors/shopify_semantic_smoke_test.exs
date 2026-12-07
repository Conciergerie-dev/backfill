# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ShopifySemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "tax-inclusive gross lines retain legacy connector rollups and post balanced" do
    cash_account_id = Ecto.UUID.generate()
    revenue_account_id = Ecto.UUID.generate()

    payload = %{
      "receipt_id" => "gid://shopify/Order/1001",
      "source_id" => "gid://shopify/Order/1001",
      "source_system" => "shopify",
      "status" => "closed",
      "currency" => "USD",
      "total_amount" => "108.00",
      "subtotal" => "100.00",
      "tax_amount" => "8.00",
      "discount_amount" => "0.00",
      "receipt_date" => "2026-05-18",
      "deposit_to_account_id" => cash_account_id,
      "revenue_account_id" => revenue_account_id,
      "line_items" => [
        %{
          "line_ref" => "gid://shopify/LineItem/2001",
          "line_type" => "product",
          "description" => "Synthetic Service",
          "amount" => "108.00",
          "tax_amount" => "8.00",
          "amount_includes_tax" => false
        }
      ]
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = SalesReceipt.from_payload(validated)
    canonical_map = SalesReceipt.to_map(canonical)

    assert Decimal.equal?(canonical.subtotal, Decimal.new("108.00"))
    assert Decimal.equal?(canonical.tax_amount, Decimal.new("0"))
    assert Decimal.equal?(canonical.discount_amount, Decimal.new("0"))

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

    assert {:ok, result} =
             SalesReceiptPack.execute(version, %{
               account_map: %{"revenue" => %{id: revenue_account_id, code: nil}}
             })

    assert [cash_line, revenue_line] = result.lines
    assert cash_line.account_id == cash_account_id
    assert cash_line.debit_amount == Decimal.new("108.00")
    assert revenue_line.account_id == revenue_account_id
    assert revenue_line.credit_amount == Decimal.new("108.00")
  end
end
