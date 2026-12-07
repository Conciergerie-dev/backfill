# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantSyncCursor do
  @moduledoc """
  Ash resource for tracking sync cursors per connector stream.

  Stores cursor values and state for incremental sync from external systems.
  Unique per tenant/connector/connection/stream combination.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Import,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("tenant_sync_cursors")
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
    attribute(:connection_id, :string, allow_nil?: false)
    attribute(:stream, :string, allow_nil?: false)
    attribute(:cursor_value, :string)
    attribute(:last_synced_at, :utc_datetime_usec)
    attribute(:state, :map, default: %{}, allow_nil?: false)
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_connector_connection_stream, [
      :tenant_id,
      :connector,
      :connection_id,
      :stream
    ])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:connector, :connection_id, :stream, :cursor_value, :state])
    end

    update :update do
      primary?(true)
      accept([:cursor_value, :last_synced_at, :state])
    end

    update :advance_cursor do
      accept([:cursor_value])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:last_synced_at, DateTime.utc_now())
      end)
    end

    update :reset_cursor do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:cursor_value, nil)
        |> Ash.Changeset.change_attribute(:state, %{})
      end)
    end

    read :for_stream do
      argument(:connector, :string, allow_nil?: false)
      argument(:connection_id, :string, allow_nil?: false)
      argument(:stream, :string, allow_nil?: false)

      filter(
        expr(
          connector == ^arg(:connector) and
            connection_id == ^arg(:connection_id) and
            stream == ^arg(:stream)
        )
      )
    end
  end
end
