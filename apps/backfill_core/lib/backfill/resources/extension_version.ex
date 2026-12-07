# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ExtensionVersion do
  @moduledoc """
  Read-only deployed version identity referenced by stored accounting provenance.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("extension_versions")
    repo(Backfill.Repo)
    migration_types(version: :integer, status: :version_status)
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

    attribute :version, :integer do
      allow_nil?(false)
      public?(true)
    end

    attribute :semver, :string do
      public?(true)
    end

    attribute :source_files, :map do
      default(%{})
      allow_nil?(false)
      public?(true)
    end

    attribute :compiled_files, :map do
      default(%{})
      allow_nil?(false)
      public?(true)
    end

    attribute :manifest, :map do
      default(%{})
      allow_nil?(false)
      public?(true)
    end

    attribute :content_digest, :string do
      allow_nil?(false)
      public?(true)
      writable?(false)
      description("SHA-256 of canonical source files, compiled files, and manifest content")
    end

    attribute :status, :atom do
      allow_nil?(false)
      default(:draft)
      public?(true)
      constraints(one_of: [:draft, :observation, :live, :disabled])
    end

    attribute :deployment_mode, :atom do
      allow_nil?(false)
      default(:live)
      public?(true)
      constraints(one_of: [:live, :observation])
    end

    attribute :source_maps, :map do
      default(%{})
      public?(true)
    end

    attribute :deployed_by, :uuid do
      public?(true)
    end

    timestamps(type: :utc_datetime_usec)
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
  end

  actions do
    defaults([:read])

    read :for_extension do
      argument(:extension_id, :uuid, allow_nil?: false)

      filter(expr(extension_id == ^arg(:extension_id)))

      prepare(fn query, _context ->
        Ash.Query.sort(query, version: :desc)
      end)
    end
  end
end
