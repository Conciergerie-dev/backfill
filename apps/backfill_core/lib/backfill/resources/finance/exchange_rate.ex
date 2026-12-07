# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ExchangeRate do
  @moduledoc "Tenant-scoped, auditable exchange-rate quote."
  use Ash.Resource,
    domain: Backfill.Domains.Finance,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "admin:write"

  postgres do
    table("finance_exchange_rates")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:rate_date, :date, allow_nil?: false)
    attribute(:from_currency, :string, allow_nil?: false)
    attribute(:to_currency, :string, allow_nil?: false)
    attribute(:rate, :decimal, allow_nil?: false, constraints: [greater_than: 0])

    attribute :rate_type, :atom do
      constraints(one_of: [:spot, :closing, :manual_adjustment])
      allow_nil?(false)
      default(:spot)
    end

    attribute(:source, :string, allow_nil?: false)
    attribute(:source_reference, :string)
    attribute(:observed_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:metadata, :map, default: %{}, allow_nil?: false)
    attribute(:active, :boolean, default: true, allow_nil?: false)
    attribute(:supersedes_rate_id, :uuid)
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:provider_quote, [
      :tenant_id,
      :rate_date,
      :from_currency,
      :to_currency,
      :rate_type,
      :source,
      :source_reference
    ])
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

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :rate_date,
        :from_currency,
        :to_currency,
        :rate,
        :rate_type,
        :source,
        :source_reference,
        :observed_at,
        :metadata,
        :supersedes_rate_id
      ])

      change(
        {Backfill.Money.Changes.NormalizeCurrencyFields, fields: [:from_currency, :to_currency]}
      )
    end

    update :deactivate do
      accept([])
      change(set_attribute(:active, false))
    end
  end
end
