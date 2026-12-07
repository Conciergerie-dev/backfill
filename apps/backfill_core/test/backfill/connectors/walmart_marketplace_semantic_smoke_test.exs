# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.WalmartMarketplaceSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "Walmart sales receipt validates, canonicalizes, posts typed lines, and balances" do
    clearing_account_id = Ecto.UUID.generate()

    account_map = %{
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "po-1",
      "source_id" => "po-1",
      "source_system" => "walmart_marketplace",
      "document_number" => "po-1",
      "status" => "closed",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-06-02",
      "receipt_date" => "2026-06-02",
      "deposit_to_account_id" => clearing_account_id,
      "line_items" => [
        %{
          "line_ref" => "1:0",
          "line_type" => "product",
          "description" => "Widget",
          "amount" => "90.00"
        },
        %{
          "line_ref" => "1:1",
          "line_type" => "shipping",
          "description" => "Shipping",
          "amount" => "10.00"
        }
      ],
      "metadata" => %{
        "walmart_marketplace" => %{
          "provenance" => %{"objectType" => "purchase_order", "objectId" => "po-1"}
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = SalesReceipt.from_payload(validated)
    canonical_map = SalesReceipt.to_map(canonical)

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

    assert Enum.find(result.lines, &(&1.account_id == clearing_account_id)).debit_amount ==
             Decimal.new("100.00")

    assert_balanced(result.lines)
  end

  defp assert_balanced(lines) do
    debits =
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.debit_amount || Decimal.new(0)))

    credits =
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.credit_amount || Decimal.new(0)))

    assert Decimal.equal?(debits, credits)
  end
end
