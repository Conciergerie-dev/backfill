# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantFeature do
  @moduledoc """
  Per-tenant feature enablement. Flag keys are defined in code;
  a row here means the flag is explicitly enabled for a tenant.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "admin:read", write: "admin:write"

  postgres do
    table("tenant_features")
    repo(Backfill.Repo)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:flag_key, :string, allow_nil?: false)
    attribute(:enabled, :boolean, allow_nil?: false, default: true)
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_flag_tenant, [:flag_key, :tenant_id])
  end

  relationships do
    belongs_to :tenant, Backfill.Resources.Tenant do
      allow_nil?(false)
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:flag_key, :enabled])
      argument(:tenant_id, :uuid, allow_nil?: false)
      change(manage_relationship(:tenant_id, :tenant, type: :append))
    end

    update :update do
      accept([:enabled])
    end
  end
end
