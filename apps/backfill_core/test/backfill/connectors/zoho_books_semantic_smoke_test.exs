# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ZohoBooksSemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Resources.CanonicalVersion

  @fixture_dir Path.expand("../../fixtures/legacy_connector_payloads/zoho_books", __DIR__)

  @cases [
    {"invoice.json", Backfill.Inbound.Payloads.Invoice, Backfill.Canonical.Invoice,
     Backfill.Policies.InvoicePack, "invoice"},
    {"payment.json", Backfill.Inbound.Payloads.Payment, Backfill.Canonical.Payment,
     Backfill.Policies.PaymentPack, "payment"},
    {"expense.json", Backfill.Inbound.Payloads.Expense, Backfill.Canonical.Expense,
     Backfill.Policies.ExpensePack, "expense"},
    {"vendor_bill.json", Backfill.Inbound.Payloads.VendorBill, Backfill.Canonical.VendorBill,
     Backfill.Policies.VendorBillPack, "vendor_bill"},
    {"credit_memo.json", Backfill.Inbound.Payloads.CreditMemo, Backfill.Canonical.CreditMemo,
     Backfill.Policies.CreditMemoPack, "credit_memo"}
  ]

  for {fixture_name, payload_module, canonical_module, pack_module, document_type} <- @cases do
    test "#{document_type} fixture validates, canonicalizes, posts, and balances" do
      payload = fixture!(unquote(fixture_name))

      assert {:ok, validated} = unquote(payload_module).validate(payload)
      canonical = unquote(canonical_module).from_payload(validated)
      canonical_map = unquote(canonical_module).to_map(canonical)

      version =
        struct(CanonicalVersion, %{
          id: Ecto.UUID.generate(),
          document_type: unquote(document_type),
          source_id: payload["source_id"],
          currency: payload["currency"],
          total_amount: Decimal.new(payload["total_amount"] || payload["amount"]),
          document_date: document_date(payload),
          lines: canonical_map["lines"] || [],
          payload: canonical_map
        })

      assert {:ok, result} = unquote(pack_module).execute(version, config())
      assert result.lines != []
      assert_balanced(result.lines)
    end
  end

  defp fixture!(name) do
    @fixture_dir
    |> Path.join(name)
    |> File.read!()
    |> Jason.decode!()
  end

  defp document_date(payload) do
    value = payload["document_date"] || payload["expense_date"]
    if value, do: Date.from_iso8601!(value), else: Date.utc_today()
  end

  defp config do
    %{
      account_map: %{
        "ar" => account(),
        "cash" => account(),
        "revenue" => %{id: "11111111-1111-4111-8111-111111111111", code: nil},
        "shipping_income" => %{id: "33333333-3333-4333-8333-333333333333", code: nil},
        "tax" => %{id: "22222222-2222-4222-8222-222222222222", code: nil},
        "expense" => %{id: "55555555-5555-4555-8555-555555555555", code: nil},
        "inventory" => account(),
        "shipping_cost" => account(),
        "ap" => account()
      }
    }
  end

  defp account, do: %{id: Ecto.UUID.generate(), code: nil}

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
