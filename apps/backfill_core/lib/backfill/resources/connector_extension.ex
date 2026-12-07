# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ConnectorExtension do
  @moduledoc """
  Read-only deployed connector identity used by stored accounting provenance.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("connector_extensions")
    repo(Backfill.Repo)

    identity_index_names(
      unique_extension_version: "connector_extensions_unique_extension_version"
    )

    migration_types(streams: :jsonb)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :tenant_id, :uuid do
      allow_nil?(false)
      public?(true)
    end

    attribute :extension_id, :uuid do
      allow_nil?(false)
      public?(true)
    end

    attribute :extension_version_id, :uuid do
      allow_nil?(false)
      public?(true)
    end

    attribute :connector_key, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :provider, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :kind, :atom do
      allow_nil?(false)
      constraints(one_of: [:source, :destination, :bidirectional])
      public?(true)
    end

    attribute :version, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :manifest, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :permissions, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :connection_schema, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :oauth_config, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :webhooks, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :streams, {:array, :map} do
      allow_nil?(false)
      default([])
      public?(true)
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_extension_version, [:tenant_id, :extension_version_id])
  end

  relationships do
    belongs_to :tenant, Backfill.Resources.Tenant do
      attribute_type(:uuid)
      source_attribute(:tenant_id)
    end

    belongs_to :extension, Backfill.Resources.Extension do
      attribute_type(:uuid)
      source_attribute(:extension_id)
    end

    belongs_to :extension_version, Backfill.Resources.ExtensionVersion do
      attribute_type(:uuid)
      source_attribute(:extension_version_id)
    end

    has_many :connections, Backfill.Resources.ConnectorConnection do
      destination_attribute(:connector_extension_id)
    end
  end

  actions do
    defaults([:read])
  end
end
