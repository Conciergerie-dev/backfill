# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ConnectorConnection do
  @moduledoc """
  Read-only connector identity and containment state referenced by accounting history.

  Native connectors use TenantConnection. Setup and runtime mutation APIs for
  this retired identity are no longer available.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("connector_connections")
    repo(Backfill.Repo)
    identity_index_names(unique_connector_connection: "connector_connections_unique_connection")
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

    attribute :connector_extension_id, :uuid do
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

    attribute :connection_id, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :label, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :provider_account_id, :string do
      public?(true)
    end

    attribute :provider_account_name, :string do
      public?(true)
    end

    attribute :secret_ref, :uuid do
      public?(true)
    end

    attribute :settings, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :stream_settings, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :oauth_metadata, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
    end

    attribute :oauth_connected_at, :utc_datetime_usec do
      public?(true)
    end

    attribute :oauth_refreshed_at, :utc_datetime_usec do
      public?(true)
    end

    attribute :oauth_revoked_at, :utc_datetime_usec do
      public?(true)
    end

    attribute :oauth_last_error, :map do
      public?(true)
    end

    attribute :status, :atom do
      allow_nil?(false)
      constraints(one_of: [:active, :disabled, :needs_reauth, :error])
      default(:disabled)
      public?(true)
    end

    attribute :execution_mode, :atom do
      allow_nil?(false)
      constraints(one_of: [:active, :observation])
      default(:observation)
      public?(true)
    end

    attribute(:containment_state, :atom,
      allow_nil?: false,
      default: :open,
      constraints: [one_of: [:open, :fencing, :draining, :contained]]
    )

    attribute(:fencing_token, :integer,
      allow_nil?: false,
      default: 0,
      constraints: [min: 0],
      writable?: false
    )

    attribute(:containment_sequence, :integer,
      allow_nil?: false,
      default: 0,
      constraints: [min: 0],
      writable?: false
    )

    attribute(:active_ledger_incident_id, :uuid, writable?: false)
    attribute(:containment_started_at, :utc_datetime_usec, writable?: false)
    attribute(:schedules_paused_at, :utc_datetime_usec, writable?: false)
    attribute(:scheduled_work_digest, :string, writable?: false)
    attribute(:in_flight_drained_at, :utc_datetime_usec, writable?: false)
    attribute(:in_flight_outcomes_digest, :string, writable?: false)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_connector_connection, [:tenant_id, :connector_key, :connection_id])
  end

  relationships do
    belongs_to :tenant, Backfill.Resources.Tenant do
      attribute_type(:uuid)
      source_attribute(:tenant_id)
    end

    belongs_to :connector_extension, Backfill.Resources.ConnectorExtension do
      attribute_type(:uuid)
      source_attribute(:connector_extension_id)
    end

    # secret_ref is a grouping UUID for tenant_secrets.ref, not a foreign key.
    has_many :secrets, Backfill.Resources.TenantSecret do
      source_attribute(:secret_ref)
      destination_attribute(:ref)
    end

    belongs_to(:active_ledger_incident, Backfill.Resources.LedgerIncident,
      attribute_type: :uuid,
      source_attribute: :active_ledger_incident_id,
      define_attribute?: false
    )

    has_many(:containment_transitions, Backfill.Resources.ConnectorContainmentTransition,
      destination_attribute: :connector_connection_id,
      sort: [sequence: :asc]
    )
  end

  actions do
    defaults([:read])

    read :by_connector_connection do
      argument(:connector_key, :string, allow_nil?: false)
      argument(:connection_id, :string, allow_nil?: false)

      filter(
        expr(
          connector_key == ^arg(:connector_key) and
            connection_id == ^arg(:connection_id)
        )
      )
    end
  end
end
