# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantDestination do
  @moduledoc """
  Ash resource for tenant data export destinations (CSV, QuickBooks, etc.).

  Configures where processed data should be sent after policy execution.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("tenant_destinations")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:destination_type, :string, allow_nil?: false)
    attribute(:enabled, :boolean, default: true, allow_nil?: false)
    attribute(:config, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_destination_per_tenant, [:tenant_id, :destination_type])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read])

    create :create do
      accept([:tenant_id, :destination_type, :enabled, :config])
      upsert?(true)
      upsert_identity(:unique_destination_per_tenant)
      change(Backfill.Changes.RetainCsvExportLocation)
    end

    update :update do
      require_atomic?(false)
      accept([:enabled, :config])
      change(Backfill.Changes.RetainCsvExportLocation)
    end

    destroy :destroy do
      require_atomic?(false)
      change(Backfill.Changes.RetainCsvExportLocation)
    end

    read :list_enabled do
      filter(expr(enabled == true))
    end
  end
end
