# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Extension do
  @moduledoc "Read-only historical extension data retained for accounting and audit history."
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("extensions")
    repo(Backfill.Repo)
    identity_index_names(unique_extension_per_tenant: "extensions_tenant_extension_key_unique")
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:extension_key, :string, allow_nil?: false)
    attribute(:enabled, :boolean, default: false, allow_nil?: false)
    attribute(:config, :map, default: %{}, allow_nil?: false)
    attribute(:failure_count, :integer, default: 0, allow_nil?: false)
    attribute(:last_error, :string)
    attribute(:last_error_at, :utc_datetime_usec)
    attribute(:circuit_opened_at, :utc_datetime_usec)
    attribute(:circuit_closed_at, :utc_datetime_usec)
    attribute(:active_version_id, :uuid, public?: true)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_extension_per_tenant, [:tenant_id, :extension_key])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to :active_version, Backfill.Resources.ExtensionVersion do
      source_attribute(:active_version_id)
      allow_nil?(true)
    end
  end

  actions do
    defaults([:read])
  end
end
