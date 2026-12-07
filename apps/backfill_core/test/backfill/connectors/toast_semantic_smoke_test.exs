# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ToastSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  test "Toast taxed and tipped check validates, uses account UUIDs, and balances" do
    clearing_account_id = Ecto.UUID.generate()
    tip_liability_account_id = Ecto.UUID.generate()

    account_map = %{
      "cash" => %{id: Ecto.UUID.generate(), code: nil},
      "revenue" => %{id: Ecto.UUID.generate(), code: nil},
      "shipping_income" => %{id: Ecto.UUID.generate(), code: nil},
      "tax" => %{id: Ecto.UUID.generate(), code: nil}
    }

    payload = %{
      "receipt_id" => "toast:restaurant-1:check:check-1",
      "source_id" => "toast:restaurant-1:check:check-1",
      "source_system" => "toast",
      "document_number" => "42",
      "status" => "closed",
      "approval_status" => "approved",
      "currency" => "USD",
      "total_amount" => "115.00",
      "document_date" => "2026-07-01",
      "receipt_date" => "2026-07-01",
      "deposit_to_account_id" => clearing_account_id,
      "location_id" => "restaurant-1",
      "line_items" => [
        %{
          "line_ref" => "selection-1",
          "line_type" => "product",
          "description" => "Dinner",
          "amount" => "90.00"
        },
        %{
          "line_ref" => "delivery-1",
          "line_type" => "shipping",
          "description" => "Delivery",
          "amount" => "10.00"
        },
        %{
          "line_ref" => "gratuity-1",
          "line_type" => "service",
          "description" => "Required gratuity",
          "amount" => "5.00",
          "account_id" => tip_liability_account_id
        },
        %{
          "line_ref" => "check-1:tax",
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "8.00"
        },
        %{
          "line_ref" => "check-1:payment_tips",
          "line_type" => "service",
          "description" => "Tips payable",
          "amount" => "2.00",
          "account_id" => tip_liability_account_id
        }
      ],
      "metadata" => %{
        "toast" => %{
          "provenance" => %{
            "providerAccountId" => "restaurant-1",
            "objectType" => "check",
            "objectId" => "check-1"
          }
        }
      }
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert canonical.deposit_to_account_id == clearing_account_id
    assert {:ok, _} = Ecto.UUID.cast(canonical.deposit_to_account_id)
    assert {:ok, _} = Ecto.UUID.cast(tip_liability_account_id)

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

    cash = Enum.find(result.lines, &(&1.account_id == clearing_account_id))
    assert cash.debit_amount == Decimal.new("115.00")

    debits =
      Enum.reduce(
        result.lines,
        Decimal.new(0),
        &Decimal.add(&2, &1.debit_amount || Decimal.new(0))
      )

    credits =
      Enum.reduce(
        result.lines,
        Decimal.new(0),
        &Decimal.add(&2, &1.credit_amount || Decimal.new(0))
      )

    assert Decimal.equal?(debits, credits)
  end
end
