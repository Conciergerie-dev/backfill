# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Banking.CurrencyReconciliationTest do
  use Backfill.DataCase

  alias Backfill.Banking.CurrencyReconciliation
  alias Backfill.Domains.Finance

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  test "compares native fees and functional values independently", %{tenant: tenant} do
    rate!(tenant.id, "EUR", "USD", "1.10")

    assert {:ok, snapshot} =
             CurrencyReconciliation.snapshot(
               tenant.id,
               "EUR",
               "USD",
               ~D[2026-07-14],
               Decimal.new("100.00"),
               Decimal.new("99.00"),
               fee_amount: Decimal.new("0.50")
             )

    assert snapshot.difference == Decimal.new("0.50")
    assert snapshot.functional_statement_ending_balance == Decimal.new("110.00")
    assert snapshot.functional_ending_book_balance == Decimal.new("108.90")
    assert snapshot.functional_fee_amount == Decimal.new("0.55")
    assert snapshot.functional_difference == Decimal.new("0.55")
    assert snapshot.fx_residual == Decimal.new("0.00")
    refute snapshot.native_balanced?
    refute snapshot.functional_balanced?
  end

  test "reports an FX residual when functional snapshots do not equal native conversion", %{
    tenant: tenant
  } do
    rate!(tenant.id, "EUR", "USD", "1.10")

    assert {:ok, snapshot} =
             CurrencyReconciliation.snapshot(
               tenant.id,
               "EUR",
               "USD",
               ~D[2026-07-14],
               Decimal.new("100"),
               Decimal.new("100"),
               functional_statement_balance: Decimal.new("110.01"),
               functional_book_balance: Decimal.new("110.00"),
               functional_tolerance: Decimal.new("0.01")
             )

    assert snapshot.difference == Decimal.new("0.00")
    assert snapshot.functional_difference == Decimal.new("0.01")
    assert snapshot.fx_residual == Decimal.new("0.01")
    assert snapshot.native_balanced?
    assert snapshot.functional_balanced?
    assert snapshot.fx_balanced?
    assert CurrencyReconciliation.balanced?(snapshot)
  end

  test "uses currency exponents for zero- and three-decimal accounts", %{tenant: tenant} do
    assert {:ok, jpy} =
             CurrencyReconciliation.snapshot(
               tenant.id,
               "JPY",
               "JPY",
               ~D[2026-07-14],
               Decimal.new("100.4"),
               Decimal.new("99.6")
             )

    assert jpy.difference == Decimal.new("1")

    assert {:ok, kwd} =
             CurrencyReconciliation.snapshot(
               tenant.id,
               "KWD",
               "KWD",
               ~D[2026-07-14],
               Decimal.new("10.0004"),
               Decimal.new("9.9996")
             )

    assert kwd.difference == Decimal.new("0.001")
  end

  test "blocks foreign reconciliation when no usable rate exists", %{tenant: tenant} do
    assert {:error, :rate_unavailable} =
             CurrencyReconciliation.snapshot(
               tenant.id,
               "EUR",
               "USD",
               ~D[2026-07-14],
               Decimal.new("100"),
               Decimal.new("100")
             )
  end

  defp rate!(tenant_id, from_currency, to_currency, rate) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: ~D[2026-07-14],
        from_currency: from_currency,
        to_currency: to_currency,
        rate: Decimal.new(rate),
        source: "provider",
        source_reference: "reconciliation-#{from_currency}-#{to_currency}",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end
end
