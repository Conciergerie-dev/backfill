# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
defmodule Backfill.Connectors.TikTokShopUsSemanticSmokeTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.RefundReceipt, as: CanonicalRefundReceipt
  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.RefundReceiptPack
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  @fixture Path.expand(
             "../../fixtures/legacy_connector_payloads/tiktok_shop_us/sales_receipt.json",
             __DIR__
           )

  @refund_fixture Path.expand(
                    "../../fixtures/legacy_connector_payloads/tiktok_shop_us/refund_receipt.json",
                    __DIR__
                  )

  test "completed US order validates, posts through UUID accounts, and balances" do
    payload = @fixture |> File.read!() |> Jason.decode!()
    clearing = payload["deposit_to_account_id"]

    account_map = %{
      "cash" => account(),
      "revenue" => account(),
      "shipping_income" => account(),
      "tax" => account()
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = CanonicalSalesReceipt.from_payload(validated)
    mapped = CanonicalSalesReceipt.to_map(canonical)
    assert canonical.deposit_to_account_id == clearing

    version =
      struct(CanonicalVersion, %{
        id: Ecto.UUID.generate(),
        document_type: "sales_receipt",
        source_id: canonical.source_id,
        currency: canonical.currency,
        total_amount: canonical.total_amount,
        document_date: canonical.document_date,
        lines: mapped["lines"],
        payload: mapped
      })

    assert {:ok, result} = SalesReceiptPack.execute(version, %{account_map: account_map})
    assert_decimal(sum(result.lines, clearing, :debit_amount), "116.00")

    assert_decimal(
      sum(result.lines, "22222222-2222-4222-8222-222222222222", :credit_amount),
      "100.00"
    )

    assert_decimal(
      sum(result.lines, "33333333-3333-4333-8333-333333333333", :credit_amount),
      "5.00"
    )

    assert_decimal(sum(result.lines, account_map["tax"].id, :credit_amount), "11.00")

    assert_decimal(
      Enum.reduce(
        result.lines,
        Decimal.new(0),
        &Decimal.add(&2, &1.debit_amount || Decimal.new(0))
      ),
      Enum.reduce(
        result.lines,
        Decimal.new(0),
        &Decimal.add(&2, &1.credit_amount || Decimal.new(0))
      )
    )
  end

  test "completed refund retains TikTok clearing UUID and balances" do
    payload = @refund_fixture |> File.read!() |> Jason.decode!()
    clearing = payload["deposit_to_account_id"]
    refund_expense = account()

    assert {:ok, validated} = RefundReceiptPayload.validate(payload)
    canonical = CanonicalRefundReceipt.from_payload(validated)
    mapped = CanonicalRefundReceipt.to_map(canonical)
    assert canonical.deposit_to_account_id == clearing

    version =
      struct(CanonicalVersion, %{
        id: Ecto.UUID.generate(),
        document_type: "refund_receipt",
        source_id: canonical.source_id,
        currency: canonical.currency,
        total_amount: canonical.total_amount,
        document_date: canonical.document_date,
        lines: mapped["lines"],
        payload: mapped
      })

    assert {:ok, result} =
             RefundReceiptPack.execute(version, %{
               account_map: %{"refund_expense" => refund_expense}
             })

    assert_decimal(sum(result.lines, refund_expense.id, :debit_amount), payload["total_amount"])
    assert_decimal(sum(result.lines, clearing, :credit_amount), payload["total_amount"])
  end

  defp account, do: %{id: Ecto.UUID.generate(), code: nil}

  defp sum(lines, id, side),
    do:
      lines
      |> Enum.filter(&(&1.account_id == id))
      |> Enum.map(&(Map.get(&1, side) || Decimal.new(0)))
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

  defp assert_decimal(actual, %Decimal{} = expected), do: assert(Decimal.equal?(actual, expected))
  defp assert_decimal(actual, expected), do: assert_decimal(actual, Decimal.new(expected))
end
