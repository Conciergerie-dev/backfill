# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ConnectorContainmentTransition do
  @moduledoc """
  Append-only marker for one runtime connector containment transition.

  The marker records the exact monotonic token that owns the transition. The
  runtime connection remains the fencing authority; this table is its audit
  history and cannot grant a permit by itself.
  """

  use Ash.Resource,
    domain: Backfill.Domains.LedgerCI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls

  use Backfill.ResourcePolicy,
    read: "connectors:read",
    write: "connectors:write",
    write_actions: []

  @states [:open, :fencing, :draining, :contained]

  postgres do
    table("connector_containment_transitions")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
      reference(:connector_connection, on_delete: :delete)
      reference(:ledger_incident, on_delete: :delete)
    end
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connector_connection_id, :uuid, allow_nil?: false)
    attribute(:ledger_incident_id, :uuid, allow_nil?: false)
    attribute(:sequence, :integer, allow_nil?: false, constraints: [min: 1])
    attribute(:event_id, :uuid, allow_nil?: false)
    attribute(:fencing_token, :integer, allow_nil?: false, constraints: [min: 1])
    attribute(:from_state, :atom, allow_nil?: false, constraints: [one_of: @states])
    attribute(:to_state, :atom, allow_nil?: false, constraints: [one_of: @states])
    attribute(:occurred_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:metadata, :map, allow_nil?: false, default: %{})
    create_timestamp(:inserted_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:connection_sequence, [:connector_connection_id, :sequence])
    identity(:tenant_event, [:tenant_id, :event_id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:connector_connection, Backfill.Resources.ConnectorConnection,
      attribute_type: :uuid,
      source_attribute: :connector_connection_id
    )

    belongs_to(:ledger_incident, Backfill.Resources.LedgerIncident,
      attribute_type: :uuid,
      source_attribute: :ledger_incident_id
    )
  end

  actions do
    defaults([:read])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :connector_connection_id,
        :ledger_incident_id,
        :sequence,
        :event_id,
        :fencing_token,
        :from_state,
        :to_state,
        :occurred_at,
        :metadata
      ])
    end

    read :for_connection do
      argument(:connector_connection_id, :uuid, allow_nil?: false)
      filter(expr(connector_connection_id == ^arg(:connector_connection_id)))
      prepare(build(sort: [sequence: :asc]))
    end
  end
end
