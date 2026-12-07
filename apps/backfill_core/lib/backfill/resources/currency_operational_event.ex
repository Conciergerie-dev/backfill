# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.CurrencyOperationalEvent do
  @moduledoc "Records currency errors and currency capability changes for a tenant."

  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "admin:write"

  postgres do
    table("currency_operational_events")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)

    attribute :event_type, :atom do
      allow_nil?(false)

      constraints(
        one_of: [
          :missing_rate,
          :stale_rate,
          :connector_rejection,
          :capability_transition
        ]
      )
    end

    attribute(:currency, :string)
    attribute(:reason, :string)
    attribute(:source, :string, allow_nil?: false)
    attribute(:metadata, :map, allow_nil?: false, default: %{})
    attribute(:occurred_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0)
    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id,
      define_attribute?: false
    )
  end

  actions do
    defaults([:read])

    create :record do
      primary?(true)

      accept([
        :tenant_id,
        :event_type,
        :currency,
        :reason,
        :source,
        :metadata,
        :occurred_at
      ])

      change({Backfill.Money.Changes.NormalizeCurrencyFields, fields: [:currency]})
    end
  end
end
