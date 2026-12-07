# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.FreshBooksSemanticSmokeTest do
  use Backfill.DataCase, async: false

  alias Backfill.Canonical.BillPayment
  alias Backfill.Canonical.CreditMemo
  alias Backfill.Canonical.Expense
  alias Backfill.Canonical.Invoice
  alias Backfill.Canonical.Payment
  alias Backfill.Canonical.VendorBill
  alias Backfill.Inbound.Payloads.BillPayment, as: BillPaymentPayload
  alias Backfill.Inbound.Payloads.CreditMemo, as: CreditMemoPayload
  alias Backfill.Inbound.Payloads.Expense, as: ExpensePayload
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload
  alias Backfill.Inbound.Payloads.VendorBill, as: VendorBillPayload
  alias Backfill.Policies.BillPaymentPack
  alias Backfill.Policies.CreditMemoPack
  alias Backfill.Policies.ExpensePack
  alias Backfill.Policies.InvoicePack
  alias Backfill.Policies.PaymentPack
  alias Backfill.Policies.VendorBillPack
  alias Backfill.Resources.CanonicalVersion

  @fixture_dir Path.expand("../../fixtures/legacy_connector_payloads/freshbooks", __DIR__)

  test "FreshBooks zero-tax posting fixtures validate, canonicalize, and balance" do
    cases = [
      {"invoice.json", InvoicePayload, Invoice, InvoicePack, "invoice", :total_amount},
      {"expense.json", ExpensePayload, Expense, ExpensePack, "expense", :amount},
      {"vendor_bill.json", VendorBillPayload, VendorBill, VendorBillPack, "vendor_bill",
       :total_amount},
      {"payment.json", PaymentPayload, Payment, PaymentPack, "payment", :amount},
      {"bill_payment.json", BillPaymentPayload, BillPayment, BillPaymentPack, "bill_payment",
       :amount},
      {"credit_memo.json", CreditMemoPayload, CreditMemo, CreditMemoPack, "credit_memo",
       :total_amount}
    ]

    for {fixture, payload_module, canonical_module, pack, document_type, amount_field} <- cases do
      payload = fixture!(fixture)
      assert {:ok, validated} = payload_module.validate(payload)
      canonical = canonical_module.from_payload(validated)
      canonical_map = canonical_module.to_map(canonical)

      version = %CanonicalVersion{
        id: Ecto.UUID.generate(),
        tenant_id: Ecto.UUID.generate(),
        document_id: Ecto.UUID.generate(),
        document_type: document_type,
        currency: canonical.currency,
        total_amount: Map.fetch!(canonical, amount_field),
        document_date: document_date(canonical),
        recorded_at: DateTime.utc_now(),
        payload_hash: "freshbooks-semantic-smoke",
        payload: canonical_map
      }

      assert {:ok, result} = pack.execute(version, %{account_map: account_map()})
      assert_balanced(result.lines)
    end
  end

  defp fixture!(name), do: @fixture_dir |> Path.join(name) |> File.read!() |> Jason.decode!()

  defp document_date(canonical) do
    Map.get(canonical, :document_date) || Map.get(canonical, :expense_date) ||
      Map.get(canonical, :payment_date) ||
      (Map.get(canonical, :occurred_at) && DateTime.to_date(canonical.occurred_at))
  end

  defp account_map do
    account = fn id -> %{id: id, code: nil} end

    %{
      "ar" => account.(Ecto.UUID.generate()),
      "ap" => account.(Ecto.UUID.generate()),
      "cash" => account.("33333333-3333-4333-8333-333333333333"),
      "expense" => account.("22222222-2222-4222-8222-222222222222"),
      "revenue" => account.(Ecto.UUID.generate()),
      "tax" => account.(Ecto.UUID.generate())
    }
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
