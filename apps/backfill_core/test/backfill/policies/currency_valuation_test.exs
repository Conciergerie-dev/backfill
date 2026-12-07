# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CurrencyValuationTest do
  use Backfill.DataCase

  alias Backfill.Domains.Finance
  alias Backfill.Policies.{CurrencyValuation, PackHelpers}

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture(%{functional_currency: "EUR"})
    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  test "dual-writes same-currency amounts with not-required provenance", %{tenant: tenant} do
    assert {:ok, valued} =
             CurrencyValuation.value(
               tenant,
               canonical(tenant, "EUR"),
               %{entry_date: ~D[2026-07-10]},
               balanced_lines("10.25")
             )

    assert valued.entry.currency_conversion_status == :not_required
    assert valued.entry.primary_transaction_currency == "EUR"
    assert valued.entry.functional_currency == "EUR"
    assert valued.entry.rate_provenance.lookup_method == :not_required

    assert Enum.all?(valued.lines, fn line ->
             line.transaction_currency == "EUR" and line.functional_currency == "EUR" and
               line.exchange_rate == Decimal.new(1) and
               line.exchange_rate_source == "not_required"
           end)
  end

  test "values a foreign currency using ISO rounding and stored provenance", %{tenant: tenant} do
    quote = rate!(tenant.id, "JPY", "EUR", "0.006123")
    foreign_tenant = %{tenant | currency_capability: :foreign_posting}

    assert {:ok, valued} =
             CurrencyValuation.value(
               foreign_tenant,
               canonical(tenant, "JPY"),
               %{entry_date: ~D[2026-07-10]},
               balanced_lines("101")
             )

    assert valued.entry.currency_conversion_status == :complete
    assert valued.entry.rate_provenance.rate_record_ids == [quote.id]

    assert Enum.all?(valued.lines, fn line ->
             Decimal.equal?(line.functional_debit_amount || line.functional_credit_amount, "0.62")
           end)
  end

  test "foreign posting requires the tenant capability", %{tenant: tenant} do
    assert {:error, %{type: :foreign_posting_disabled}} =
             CurrencyValuation.value(
               tenant,
               canonical(tenant, "USD"),
               %{entry_date: ~D[2026-07-10]},
               balanced_lines("10.00")
             )
  end

  test "single-currency capability rejects a foreign currency on any line", %{tenant: tenant} do
    lines = [
      %{line_number: 1, debit_amount: Decimal.new("10.00"), valuation_basis: :current},
      %{
        line_number: 2,
        credit_amount: Decimal.new("9.00"),
        transaction_currency: "USD",
        functional_credit_amount: Decimal.new("10.00"),
        exchange_rate: Decimal.new("1.111111"),
        exchange_rate_date: ~D[2026-07-10],
        exchange_rate_source: "original_document_posting",
        valuation_basis: :historical
      }
    ]

    assert {:error,
            %{
              type: :foreign_posting_disabled,
              transaction_currency: "USD",
              functional_currency: "EUR",
              line_number: 2
            }} =
             CurrencyValuation.value(
               tenant,
               canonical(tenant, "EUR"),
               %{entry_date: ~D[2026-07-10]},
               lines
             )
  end

  test "returns a typed error and no valued entry when a rate is absent", %{tenant: tenant} do
    foreign_tenant = %{tenant | currency_capability: :foreign_posting}

    assert {:error, %{type: :rate_unavailable, rate_date: ~D[2026-07-10]}} =
             CurrencyValuation.value(
               foreign_tenant,
               canonical(tenant, "KWD"),
               %{entry_date: ~D[2026-07-10]},
               balanced_lines("10.000")
             )
  end

  test "computes a designated functional residual last", %{tenant: tenant} do
    lines = [
      %{line_number: 1, debit_amount: Decimal.new("10.00"), valuation_basis: :current},
      %{line_number: 2, credit_amount: Decimal.new("9.99"), valuation_basis: :current},
      %{line_number: 3, valuation_basis: :functional_residual}
    ]

    assert {:ok, valued} =
             CurrencyValuation.value(
               tenant,
               canonical(tenant, "EUR"),
               %{entry_date: ~D[2026-07-10]},
               lines
             )

    residual = List.last(valued.lines)
    assert residual.valuation_basis == :functional_residual
    assert Decimal.equal?(residual.functional_credit_amount, "0.01")
    assert Decimal.equal?(residual.transaction_credit_amount, "0.01")
    assert residual.transaction_currency == "EUR"
  end

  test "ordinary foreign documents derive conversion rounding into explicit gain/loss accounts",
       %{
         tenant: tenant
       } do
    rate!(tenant.id, "USD", "EUR", "1.50")
    foreign_tenant = %{tenant | currency_capability: :foreign_posting}
    gain_account_id = Ash.UUID.generate()
    loss_account_id = Ash.UUID.generate()
    canonical = canonical(tenant, "USD")

    lines =
      [
        %{line_number: 1, debit_amount: Decimal.new("0.03"), valuation_basis: :current},
        %{line_number: 2, credit_amount: Decimal.new("0.01"), valuation_basis: :current},
        %{line_number: 3, credit_amount: Decimal.new("0.02"), valuation_basis: :current}
      ]
      |> PackHelpers.declare_valuation_with_residual(canonical, %{
        functional_currency: "EUR",
        account_map: %{
          "realized_fx_gain" => %{id: gain_account_id},
          "realized_fx_loss" => %{id: loss_account_id}
        }
      })

    assert {:ok, valued} =
             CurrencyValuation.value(
               foreign_tenant,
               canonical,
               %{entry_date: ~D[2026-07-10]},
               lines
             )

    residual = Enum.find(valued.lines, &(&1.valuation_basis == :functional_residual))
    assert residual.account_id == loss_account_id
    assert Decimal.equal?(residual.functional_debit_amount, "0.01")
    assert Decimal.equal?(sum(valued.lines, :functional_debit_amount), "0.05")
    assert Decimal.equal?(sum(valued.lines, :functional_credit_amount), "0.05")
  end

  test "balances the universal posting boundary for USD, EUR, JPY, and KWD exponents" do
    scenarios = [
      {"USD", "1.005", "1.00"},
      {"EUR", "1.005", "1.00"},
      {"JPY", "100.5", "100"},
      {"KWD", "1.2345", "1.234"}
    ]

    Enum.each(scenarios, fn {currency, amount, expected} ->
      tenant = tenant_fixture(%{functional_currency: currency})
      Repo.put_tenant(tenant.id)

      assert {:ok, valued} =
               CurrencyValuation.value(
                 tenant,
                 canonical(tenant, currency),
                 %{entry_date: ~D[2026-07-10]},
                 balanced_lines(amount)
               )

      debit = Enum.find(valued.lines, & &1.functional_debit_amount)
      credit = Enum.find(valued.lines, & &1.functional_credit_amount)

      assert Decimal.equal?(debit.functional_debit_amount, expected)
      assert Decimal.equal?(credit.functional_credit_amount, expected)
      assert Decimal.equal?(debit.functional_debit_amount, credit.functional_credit_amount)
    end)
  end

  defp canonical(tenant, currency) do
    %{
      id: Ash.UUID.generate(),
      tenant_id: tenant.id,
      currency: currency,
      document_date: ~D[2026-07-10],
      effective_date: nil
    }
  end

  defp balanced_lines(amount) do
    [
      %{line_number: 1, debit_amount: Decimal.new(amount), valuation_basis: :current},
      %{line_number: 2, credit_amount: Decimal.new(amount), valuation_basis: :current}
    ]
  end

  defp sum(lines, field) do
    Enum.reduce(lines, Decimal.new(0), fn line, total ->
      Decimal.add(total, Map.get(line, field) || Decimal.new(0))
    end)
  end

  defp rate!(tenant_id, from_currency, to_currency, rate) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: ~D[2026-07-10],
        from_currency: from_currency,
        to_currency: to_currency,
        rate: Decimal.new(rate),
        source: "manual",
        source_reference: "valuation-test-#{from_currency}-#{to_currency}",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end
end
