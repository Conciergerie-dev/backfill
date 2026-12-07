# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantSecret do
  @moduledoc """
  Ash resource for encrypted tenant secrets with envelope encryption.

  Stores API keys, webhook secrets, and other sensitive credentials using Cloak encryption.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("tenant_secrets")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connector, :string, allow_nil?: false)
    attribute(:name, :string, allow_nil?: false)
    attribute(:ref, :uuid)
    attribute(:encrypted_value, Backfill.Types.Secret, allow_nil?: false, sensitive?: true)
    attribute(:key_id, :string)
    attribute(:rotated_at, :utc_datetime_usec)
    attribute(:revoked_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    has_many(:tenant_connections, Backfill.Resources.TenantConnection,
      destination_attribute: :secret_ref
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :connector,
        :name,
        :ref,
        :encrypted_value,
        :key_id,
        :rotated_at,
        :revoked_at
      ])
    end

    update :update do
      primary?(true)

      accept([
        :connector,
        :name,
        :ref,
        :encrypted_value,
        :key_id,
        :rotated_at,
        :revoked_at
      ])
    end
  end
end
