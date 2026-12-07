# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.RealtimeImportDedup do
  @moduledoc """
  Ash resource for realtime import deduplication with TTL expiration.

  Stores payload hashes by key with expiration timestamps to prevent duplicate processing
  of webhook/realtime events. Records automatically expire after configured TTL.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Import,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("realtime_import_dedup")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:key, :string, allow_nil?: false)
    attribute(:payload_hash, :string)
    attribute(:received_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:expires_at, :utc_datetime_usec, allow_nil?: false)
  end

  identities do
    identity(:tenant_key, [:tenant_id, :key])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :update, :destroy])

    create :create do
      primary?(true)
      accept([:tenant_id, :key, :payload_hash, :received_at, :expires_at])
    end
  end
end
