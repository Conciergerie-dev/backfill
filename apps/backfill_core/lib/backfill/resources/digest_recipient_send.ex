# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.DigestRecipientSend do
  @moduledoc "Successful digest deliveries, without storing email addresses or content."
  use Ash.Resource,
    domain: Backfill.Domains.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("digest_recipient_sends")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
    end
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:user_id, :uuid, allow_nil?: false)
    attribute(:digest_kind, :atom, constraints: [one_of: [:daily, :weekly]], allow_nil?: false)
    attribute(:period_start, :date, allow_nil?: false)
    attribute(:sent_at, :utc_datetime_usec, default: &DateTime.utc_now/0, allow_nil?: false)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id,
      allow_nil?: false
    )
  end

  identities do
    identity(:unique_recipient_digest_period, [:tenant_id, :user_id, :digest_kind, :period_start])
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:tenant_id, :user_id, :digest_kind, :period_start])
    end
  end
end
