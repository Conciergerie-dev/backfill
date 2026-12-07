# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ExecutionManifest do
  @moduledoc """
  Immutable, content-addressed inputs for a policy execution.

  A manifest stores the complete configuration, code, and clock components used
  to interpret a canonical version. The component content is retained alongside
  its digest so a historical policy run can be explained and replayed rather
  than merely compared to an opaque hash.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Workflow,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("execution_manifests")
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
    attribute(:schema_version, :integer, allow_nil?: false, default: 1)

    attribute(:config_component, :map, allow_nil?: false)
    attribute(:config_hash, :string, allow_nil?: false)
    attribute(:code_component, :map, allow_nil?: false)
    attribute(:code_hash, :string, allow_nil?: false)
    attribute(:clock_component, :map, allow_nil?: false)
    attribute(:clock_hash, :string, allow_nil?: false)
    attribute(:composite_hash, :string, allow_nil?: false)

    create_timestamp(:inserted_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_composite_hash, [:tenant_id, :composite_hash])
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
      primary?(true)

      accept([
        :tenant_id,
        :schema_version,
        :config_component,
        :config_hash,
        :code_component,
        :code_hash,
        :clock_component,
        :clock_hash,
        :composite_hash
      ])

      upsert?(true)
      upsert_identity(:tenant_composite_hash)
      upsert_fields([])
    end

    read :by_hash do
      argument(:composite_hash, :string, allow_nil?: false)
      filter(expr(composite_hash == ^arg(:composite_hash)))
      get?(true)
    end
  end
end
