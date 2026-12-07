# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRatesTest do
  use Backfill.DataCase

  alias Backfill.Domains.Finance
  alias Backfill.Finance.FxRates
  alias Backfill.Money.OperationalStatus

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  test "exposes the carry-forward window used by default lookups" do
    assert FxRates.default_max_age_days() == 5
  end

  test "prefers an exact manual quote and returns provenance", %{tenant: tenant} do
    provider = rate!(tenant.id, ~D[2026-07-10], "EUR", "USD", "1.10", "provider")
    manual = rate!(tenant.id, ~D[2026-07-10], "EUR", "USD", "1.12", "manual")

    assert {:ok, quote} = FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-10])
    assert quote.rate == Decimal.new("1.12")
    assert quote.lookup_method == :exact
    assert quote.rate_record_ids == [manual.id]
    refute provider.id in quote.rate_record_ids
  end

  test "snapshot lookup matches the live lookup without loading mutable rates", %{tenant: tenant} do
    rate = rate!(tenant.id, ~D[2026-07-10], "EUR", "USD", "1.12", "manual")

    assert {:ok, live} = FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-10])
    assert {:ok, snapshot} = FxRates.rate_from_snapshot([rate], "EUR", "USD", ~D[2026-07-10])

    assert snapshot.rate == live.rate
    assert snapshot.lookup_method == live.lookup_method
    assert snapshot.rate_record_ids == live.rate_record_ids
    assert snapshot.effective_date == live.effective_date
  end

  test "snapshot lookup accepts only spot rates", %{tenant: tenant} do
    closing =
      rate!(tenant.id, ~D[2026-07-10], "EUR", "USD", "1.12", "closing", :closing)

    assert {:error, :rate_unavailable} =
             FxRates.rate_from_snapshot([closing], "EUR", "USD", ~D[2026-07-10])
  end

  test "snapshot lookup preserves stale and missing reasons and operational events", %{
    tenant: tenant
  } do
    stale = rate!(tenant.id, ~D[2026-06-01], "EUR", "USD", "1.10", "provider")

    assert {:error, :stale_rate} =
             FxRates.rate_from_snapshot([stale], "EUR", "USD", ~D[2026-07-10],
               tenant_id: tenant.id
             )

    assert {:error, :rate_unavailable} =
             FxRates.rate_from_snapshot([], "JPY", "KWD", ~D[2026-07-10], tenant_id: tenant.id)

    events = OperationalStatus.load(tenant.id).events
    assert Enum.any?(events, &(&1.event_type == "stale_rate" and &1.currency == "EUR"))
    assert Enum.any?(events, &(&1.event_type == "missing_rate" and &1.currency == "JPY"))
  end

  test "supports bounded carry-forward, inverse, and deterministic triangulation", %{
    tenant: tenant
  } do
    eur_usd = rate!(tenant.id, ~D[2026-07-09], "EUR", "USD", "1.10", "provider")
    gbp_usd = rate!(tenant.id, ~D[2026-07-10], "GBP", "USD", "1.25", "provider")

    assert {:ok, carried} = FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-11])
    assert carried.lookup_method == :carry_forward
    assert carried.rate_record_ids == [eur_usd.id]

    assert {:ok, inverse} = FxRates.rate_on(tenant.id, "USD", "EUR", ~D[2026-07-10])
    assert inverse.lookup_method == :inverse

    assert {:ok, triangulated} = FxRates.rate_on(tenant.id, "GBP", "EUR", ~D[2026-07-10])
    assert triangulated.lookup_method == :triangulated
    assert Enum.sort(triangulated.rate_record_ids) == Enum.sort([gbp_usd.id, eur_usd.id])
  end

  test "uses the newest eligible quote across month boundaries", %{tenant: tenant} do
    older = rate!(tenant.id, ~D[2026-06-30], "EUR", "USD", "1.10", "provider")
    newer = rate!(tenant.id, ~D[2026-07-01], "EUR", "USD", "1.11", "provider")

    assert {:ok, quote} =
             FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-02], max_age_days: 5)

    assert quote.rate == Decimal.new("1.11")
    assert quote.effective_date == ~D[2026-07-01]
    assert quote.rate_record_ids == [newer.id]
    refute older.id in quote.rate_record_ids
  end

  test "prefers a manual quote on the selected carry-forward date", %{tenant: tenant} do
    provider = rate!(tenant.id, ~D[2026-07-01], "EUR", "USD", "1.10", "provider")
    manual = rate!(tenant.id, ~D[2026-07-01], "EUR", "USD", "1.13", "manual")

    assert {:ok, quote} =
             FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-02], max_age_days: 5)

    assert quote.rate == Decimal.new("1.13")
    assert quote.rate_record_ids == [manual.id]
    refute provider.id in quote.rate_record_ids
  end

  test "triangulation reports the older leg as its effective date", %{tenant: tenant} do
    rate!(tenant.id, ~D[2026-06-30], "GBP", "USD", "1.25", "provider")
    rate!(tenant.id, ~D[2026-07-01], "EUR", "USD", "1.10", "provider")

    assert {:ok, quote} =
             FxRates.rate_on(tenant.id, "GBP", "EUR", ~D[2026-07-02], max_age_days: 5)

    assert quote.effective_date == ~D[2026-06-30]
  end

  test "distinguishes stale and missing quotes", %{tenant: tenant} do
    rate!(tenant.id, ~D[2026-06-01], "EUR", "USD", "1.10", "provider")

    assert {:error, :stale_rate} = FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-10])
    assert {:error, :rate_unavailable} = FxRates.rate_on(tenant.id, "JPY", "KWD", ~D[2026-07-10])
  end

  test "bounds lookup to the requested window and relevant direct, inverse, and pivot pairs", %{
    tenant: tenant
  } do
    Enum.each(1..40, fn days_ago ->
      rate!(
        tenant.id,
        Date.add(~D[2026-07-10], -days_ago),
        "AUD",
        "CAD",
        "0.90",
        "provider-#{days_ago}"
      )
    end)

    relevant = rate!(tenant.id, ~D[2026-07-09], "EUR", "USD", "1.10", "provider")

    assert {:ok, quote} =
             FxRates.rate_on(tenant.id, "EUR", "USD", ~D[2026-07-10], max_age_days: 2)

    assert quote.rate_record_ids == [relevant.id]
  end

  test "same-currency lookup returns one without a stored quote", %{tenant: tenant} do
    assert {:ok, quote} = FxRates.rate_on(tenant.id, "eur", "EUR", ~D[2026-07-10])
    assert quote.rate == Decimal.new(1)
    assert quote.lookup_method == :not_required
    assert quote.rate_record_ids == []
  end

  defp rate!(tenant_id, date, from, to, rate, source, rate_type \\ :spot) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: date,
        from_currency: from,
        to_currency: to,
        rate: Decimal.new(rate),
        rate_type: rate_type,
        source: source,
        source_reference: "#{source}-#{from}-#{to}-#{date}",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end
end
