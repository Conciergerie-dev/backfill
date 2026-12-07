# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.OperationalStatusTest do
  use Backfill.DataCase

  alias Backfill.Finance.FxRates
  alias Backfill.Money.{OperationalEvents, OperationalStatus}

  import Backfill.TenantsFixtures

  test "groups durable events by tenant, currency, and rejection reason" do
    tenant = tenant_fixture()
    other_tenant = tenant_fixture()

    OperationalEvents.record(tenant.id, :connector_rejection,
      currency: "EUR",
      reason: "Connector does not support currency EUR",
      source: "connector_ingest"
    )

    OperationalEvents.record(tenant.id, :connector_rejection,
      currency: "EUR",
      reason: "Connector does not support currency EUR",
      source: "connector_ingest"
    )

    status = OperationalStatus.load(tenant.id)

    assert [event] = status.events
    assert event.event_type == "connector_rejection"
    assert event.currency == "EUR"
    assert event.count == 2
    assert OperationalStatus.load(other_tenant.id).events == []
  end

  test "missing-rate lookup records the requested currency and pair" do
    tenant = tenant_fixture()

    assert {:error, :rate_unavailable} =
             FxRates.rate_on(tenant.id, "KWD", "JPY", ~D[2026-07-14])

    assert [%{event_type: "missing_rate", currency: "KWD", count: 1} = event] =
             OperationalStatus.load(tenant.id).events

    assert event.reason =~ "KWD->JPY"
  end
end
