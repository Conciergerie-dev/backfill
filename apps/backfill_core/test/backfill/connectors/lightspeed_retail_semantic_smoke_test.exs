# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.LightspeedRetailSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "Lightspeed ordinary sale validates, canonicalizes, posts, and balances" do
    clearing_account_id = Ecto.UUID.generate()
    revenue_account_id = Ecto.UUID.generate()
    tax_account_id = Ecto.UUID.generate()

    payload = %{
      "receipt_id" => "lightspeed_retail:retailer-1:sale:sale-1",
      "source_id" => "lightspeed_retail:retailer-1:sale:sale-1",
      "source_system" => "lightspeed_retail",
      "document_number" => "R-1001",
      "status" => "closed",
      "approval_status" => "approved",
      "currency" => "USD",
      "total_amount" => "10.80",
      "document_date" => "2026-07-10",
      "receipt_date" => "2026-07-10",
      "deposit_to_account_id" => clearing_account_id,
      "revenue_account_id" => revenue_account_id,
      "location_id" => "outlet-1",
      "register_id" => "register-1",
      "line_items" => [
        %{
          "line_ref" => "line-1",
          "line_type" => "product",
          "product_id" => "product-1",
          "description" => "Shirt",
          "quantity" => "1",
          "unit_amount" => "10.00",
          "amount" => "10.00",
          "account_id" => revenue_account_id
        },
        %{
          "line_ref" => "tax",
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "0.80",
          "account_id" => tax_account_id
        }
      ],
      "metadata" => %{
        "lightspeed_retail" => %{
          "provenance" => %{
            "retailerId" => "retailer-1",
            "saleId" => "sale-1",
            "version" => 12,
            "apiVersion" => "2026-07",
            "stream" => "sales.poll"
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

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: revenue_account_id, code: nil},
      "tax" => %{id: tax_account_id, code: nil}
    }

    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})
    cash = Enum.find(result.lines, &(&1.account_id == clearing_account_id))
    revenue = Enum.find(result.lines, &(&1.account_id == revenue_account_id))
    tax = Enum.find(result.lines, &(&1.account_id == tax_account_id))

    assert cash.debit_amount == Decimal.new("10.80")
    assert revenue.credit_amount == Decimal.new("10.00")
    assert tax.credit_amount == Decimal.new("0.80")

    debits = Enum.reduce(result.lines, Decimal.new(0), &Decimal.add(&1.debit_amount || 0, &2))
    credits = Enum.reduce(result.lines, Decimal.new(0), &Decimal.add(&1.credit_amount || 0, &2))
    assert Decimal.equal?(debits, credits)
  end
end
