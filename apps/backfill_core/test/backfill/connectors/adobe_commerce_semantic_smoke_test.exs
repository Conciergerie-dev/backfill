# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.AdobeCommerceSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt, as: CanonicalSalesReceipt
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload
  alias Backfill.Policies.SalesReceiptPack
  alias Backfill.Resources.CanonicalVersion

  @fixture Path.expand(
             "../../fixtures/legacy_connector_payloads/adobe_commerce/sales_receipt.json",
             __DIR__
           )

  test "paid invoice fixture validates, canonicalizes, uses clearing UUID, and balances" do
    payload = @fixture |> File.read!() |> Jason.decode!()
    clearing_account_id = payload["deposit_to_account_id"]

    account_map = %{
      "cash" => account(),
      "revenue" => account(),
      "shipping_income" => account(),
      "tax" => account(),
      "discount" => account()
    }

    assert {:ok, validated} = SalesReceiptPayload.validate(payload)
    canonical = CanonicalSalesReceipt.from_payload(validated)
    canonical_map = CanonicalSalesReceipt.to_map(canonical)

    assert canonical.deposit_to_account_id == clearing_account_id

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
    assert_decimal(debit_sum(result.lines, clearing_account_id), "105.00")
    assert_decimal(credit_sum(result.lines, account_map["revenue"].id), "100.00")
    assert_decimal(credit_sum(result.lines, account_map["shipping_income"].id), "5.00")
    assert_decimal(credit_sum(result.lines, account_map["tax"].id), "10.00")
    assert_decimal(debit_sum(result.lines, account_map["discount"].id), "10.00")
    assert_balanced(result.lines)
  end

  defp account, do: %{id: Ecto.UUID.generate(), code: nil}

  defp debit_sum(lines, account_id) do
    lines
    |> Enum.filter(&(&1.account_id == account_id))
    |> Enum.map(&(&1.debit_amount || Decimal.new(0)))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp credit_sum(lines, account_id) do
    lines
    |> Enum.filter(&(&1.account_id == account_id))
    |> Enum.map(&(&1.credit_amount || Decimal.new(0)))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp assert_decimal(actual, expected) do
    assert Decimal.equal?(actual, Decimal.new(expected)),
           "expected #{Decimal.to_string(actual)} to equal #{expected}"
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

    assert Decimal.equal?(debits, credits)
  end
end
