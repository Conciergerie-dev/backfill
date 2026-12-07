# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BankTransferCurrencyTest do
  use Backfill.DataCase

  alias Backfill.Domains.Finance
  alias Backfill.Policies.{BankTransferPack, CurrencyValuation}
  alias Backfill.Policies.Error.ValidationError
  alias Backfill.Resources.CanonicalVersion

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture(%{functional_currency: "USD"})
    Repo.put_tenant(tenant.id)
    {:ok, tenant: %{tenant | currency_capability: :foreign_posting}}
  end

  test "same-currency transfers retain the ordinary two-line posting", %{tenant: tenant} do
    version = version(tenant, "USD", "100.00", %{})

    assert {:ok, policy} = BankTransferPack.execute(version, %{})
    assert {:ok, valued} = CurrencyValuation.value(tenant, version, policy.entry, policy.lines)

    assert length(valued.lines) == 2
    assert valued.entry.currency_conversion_status == :not_required
    assert_amount(valued.lines, :functional_debit_amount, "100.00")
    assert_amount(valued.lines, :functional_credit_amount, "100.00")
  end

  test "cross-currency transfers value both legs and post an explicit residual", %{
    tenant: tenant
  } do
    rate!(tenant.id, "EUR", "1.20")
    rate!(tenant.id, "GBP", "1.50")

    version =
      version(tenant, "EUR", "100.00", %{
        "destination_amount" => "78.00",
        "destination_currency" => "GBP",
        "exchange_rate" => "0.78",
        "residual_account_id" => Ash.UUID.generate(),
        "residual_type" => "fee"
      })

    assert {:ok, policy} = BankTransferPack.execute(version, %{})
    assert {:ok, valued} = CurrencyValuation.value(tenant, version, policy.entry, policy.lines)

    assert valued.entry.currency_conversion_status == :complete
    assert length(valued.lines) == 3

    destination = Enum.find(valued.lines, &(&1.line_number == 1))
    source = Enum.find(valued.lines, &(&1.line_number == 2))
    residual = Enum.find(valued.lines, &(&1.line_number == 3))

    assert destination.transaction_currency == "GBP"
    assert Decimal.equal?(destination.transaction_debit_amount, "78.00")
    assert Decimal.equal?(destination.functional_debit_amount, "117.00")
    assert source.transaction_currency == "EUR"
    assert Decimal.equal?(source.transaction_credit_amount, "100.00")
    assert Decimal.equal?(source.functional_credit_amount, "120.00")
    assert residual.transaction_currency == "USD"
    assert Decimal.equal?(residual.functional_debit_amount, "3.00")
    assert residual.metadata.residual_type == "fee"
    assert residual.metadata.source_to_destination_exchange_rate == "0.78"
  end

  test "cross-currency transfers reject an implicit residual account", %{tenant: tenant} do
    version =
      version(tenant, "EUR", "100.00", %{
        "destination_amount" => "80.00",
        "destination_currency" => "GBP",
        "residual_type" => "fx"
      })

    assert_raise ValidationError, ~r/requires an explicit FX or fee residual account/, fn ->
      BankTransferPack.execute(version, %{})
    end
  end

  defp version(tenant, currency, amount, extra_payload) do
    payload =
      Map.merge(
        %{
          "amount" => amount,
          "currency" => currency,
          "from_account_id" => Ash.UUID.generate(),
          "to_account_id" => Ash.UUID.generate(),
          "transfer_date" => "2026-07-10"
        },
        extra_payload
      )

    %CanonicalVersion{
      id: Ash.UUID.generate(),
      tenant_id: tenant.id,
      document_type: "finance.bank_transfer",
      currency: currency,
      total_amount: Decimal.new(amount),
      document_date: ~D[2026-07-10],
      payload: payload
    }
  end

  defp rate!(tenant_id, from_currency, rate) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: ~D[2026-07-10],
        from_currency: from_currency,
        to_currency: "USD",
        rate: Decimal.new(rate),
        source: "manual",
        source_reference: "bank-transfer-#{from_currency}-USD",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end

  defp assert_amount(lines, field, expected) do
    assert Enum.any?(lines, fn line ->
             value = Map.get(line, field)
             value && Decimal.equal?(value, expected)
           end)
  end
end
