# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.RecurlySemanticSmokeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Invoice, as: CanonicalInvoice
  alias Backfill.Canonical.Payment, as: CanonicalPayment
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload
  alias Backfill.Policies.InvoicePack
  alias Backfill.Policies.PaymentPack
  alias Backfill.Resources.CanonicalVersion

  @fixture_dir Path.expand("../../fixtures/legacy_connector_payloads/recurly", __DIR__)

  test "eligible charge invoice fixture validates, canonicalizes, and balances" do
    payload = fixture!("invoice.json")
    account_map = account_map()

    assert {:ok, validated} = InvoicePayload.validate(payload)
    canonical = CanonicalInvoice.from_payload(validated)
    canonical_map = CanonicalInvoice.to_map(canonical)

    version =
      canonical_version(
        "invoice",
        canonical.source_id,
        canonical.currency,
        canonical.total_amount,
        document_date: canonical.document_date,
        lines: canonical_map["lines"],
        payload: canonical_map
      )

    assert {:ok, result} = InvoicePack.execute(version, %{account_map: account_map})

    assert_decimal(debit_sum(result.lines, account_map["ar"].id), "99.00")
    assert_decimal(credit_sum(result.lines, account_map["revenue"].id), "90.00")
    assert_decimal(credit_sum(result.lines, account_map["tax"].id), "9.00")
    assert_balanced(result.lines)
  end

  test "eligible allocated payment fixture uses Recurly clearing and balances" do
    payload = fixture!("payment.json")
    account_map = account_map()

    assert {:ok, validated} = PaymentPayload.validate(payload)
    canonical = CanonicalPayment.from_payload(validated)
    canonical_map = CanonicalPayment.to_map(canonical)

    assert canonical.deposit_to_account_id == payload["deposit_to_account_id"]
    assert [%{invoice_id: "inv_1", amount: allocation_amount}] = canonical.allocations
    assert_decimal(allocation_amount, "99.00")

    version =
      canonical_version("payment", canonical.source_id, canonical.currency, canonical.amount,
        document_date: DateTime.to_date(canonical.occurred_at),
        lines: [],
        payload: canonical_map
      )

    assert {:ok, result} = PaymentPack.execute(version, %{account_map: account_map})

    assert_decimal(debit_sum(result.lines, payload["deposit_to_account_id"]), "99.00")
    assert_decimal(credit_sum(result.lines, account_map["ar"].id), "99.00")
    assert_balanced(result.lines)
  end

  defp fixture!(name) do
    @fixture_dir
    |> Path.join(name)
    |> File.read!()
    |> Jason.decode!()
  end

  defp canonical_version(document_type, source_id, currency, total_amount, attrs) do
    struct(
      CanonicalVersion,
      Keyword.merge(
        [
          id: Ecto.UUID.generate(),
          document_type: document_type,
          source_id: source_id,
          currency: currency,
          total_amount: total_amount
        ],
        attrs
      )
    )
  end

  defp account_map do
    %{
      "ar" => account(),
      "cash" => account(),
      "revenue" => %{id: "11111111-1111-4111-8111-111111111111", code: nil},
      "tax" => account()
    }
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
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.debit_amount || Decimal.new(0)))

    credits =
      Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.credit_amount || Decimal.new(0)))

    assert Decimal.equal?(debits, credits),
           "expected debits #{Decimal.to_string(debits)} to equal credits #{Decimal.to_string(credits)}"
  end
end
