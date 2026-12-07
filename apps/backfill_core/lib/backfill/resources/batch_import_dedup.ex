# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.BatchImportDedup do
  @moduledoc """
  Ash resource for batch import deduplication tracking.

  Stores payload hashes by connector/connection/natural_key to prevent duplicate processing
  during batch imports. Tracks promotion status for canonical document creation.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Import,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("batch_import_dedup")
    repo(Backfill.Repo)

    identity_index_names(
      tenant_connector_connection_natural_key:
        "batch_import_dedup_tenant_connector_connection_natural_key_uniq"
    )
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connector, :string, allow_nil?: false)
    attribute(:connection_id, :string, allow_nil?: false)
    attribute(:natural_key, :string, allow_nil?: false)
    attribute(:payload_hash, :string, allow_nil?: false)
    attribute(:payload, :map, allow_nil?: false)
    attribute(:promoted_at, :utc_datetime_usec)
    attribute(:inserted_at, :utc_datetime_usec, allow_nil?: false)
  end

  identities do
    identity(:tenant_connector_connection_natural_key, [
      :tenant_id,
      :connector,
      :connection_id,
      :natural_key
    ])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:create, :read, :update, :destroy])
  end
end
