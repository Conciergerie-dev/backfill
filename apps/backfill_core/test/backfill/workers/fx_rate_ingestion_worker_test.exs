# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.FxRateIngestionWorkerTest do
  use Backfill.DataCase

  alias Backfill.Domains.Finance
  alias Backfill.Workers.FxRateIngestionWorker

  import Backfill.TenantsFixtures

  defmodule Provider do
    @behaviour Backfill.Finance.FxRateProvider

    @impl true
    def fetch_rates(date, base_currency, _currencies) do
      {:ok,
       [
         %{
           from_currency: "EUR",
           to_currency: base_currency,
           rate: "1.10",
           rate_date: date,
           source_reference: "daily-eur-#{date}",
           observed_at: DateTime.utc_now(),
           metadata: %{"fixture" => true}
         }
       ]}
    end
  end

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  test "persists provider quotes idempotently without replacing manual data", %{tenant: tenant} do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant.id,
        rate_date: ~D[2026-07-14],
        from_currency: "EUR",
        to_currency: "USD",
        rate: "1.12",
        source: "manual",
        source_reference: "manual-eur",
        observed_at: DateTime.utc_now()
      },
      tenant: tenant.id,
      authorize?: false
    )

    assert :ok =
             FxRateIngestionWorker.ingest(
               tenant.id,
               ~D[2026-07-14],
               "USD",
               ["EUR"],
               Provider
             )

    assert :ok =
             FxRateIngestionWorker.ingest(
               tenant.id,
               ~D[2026-07-14],
               "USD",
               ["EUR"],
               Provider
             )

    rates = Finance.list_exchange_rates!(tenant: tenant.id, authorize?: false)
    assert Enum.count(rates, &(&1.source == "manual")) == 1
    assert Enum.count(rates, &(&1.source == "provider")) == 1
  end

  test "Oban args use JSON string keys", %{tenant: tenant} do
    assert {:ok, job} =
             FxRateIngestionWorker.enqueue(tenant.id, ~D[2026-07-14], "USD", ["EUR", "JPY"])

    assert job.args == %{
             "tenant_id" => tenant.id,
             "rate_date" => "2026-07-14",
             "base_currency" => "USD",
             "currencies" => ["EUR", "JPY"]
           }
  end
end
