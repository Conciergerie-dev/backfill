# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TenantConnectionDefaultsTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Domains.Platform
  alias Backfill.Resources.TenantConnection

  test "creates stripe connection with default sync_settings and import_config" do
    tenant_id = Ecto.UUID.generate()

    tenant =
      Platform.create_tenant!(%{id: tenant_id, name: "Test Tenant", slug: "test-#{tenant_id}"},
        tenant: tenant_id
      )

    connection =
      Ash.create!(
        TenantConnection,
        %{
          connector: "stripe",
          connection_id: "stripe-test",
          label: "Stripe Test",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    assert %{"invoices" => %{"enabled" => true}} = connection.sync_settings
    assert %{"customers" => %{"enabled" => true}} = connection.sync_settings

    assert %{
             "date_field" => "updated_at",
             "default_lookback_days" => 7,
             "max_items_per_run" => 5_000
           } = connection.import_config
  end
end
