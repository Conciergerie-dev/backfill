# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.LedgerIncidentTransition do
  @moduledoc """
  Append-only state marker for an Incident Rewind incident.

  Records each step from `requested` through connector containment and scope
  resolution. The terminal states are `scope_ready` and `failed`.
  """

  use Ash.Resource,
    domain: Backfill.Domains.LedgerCI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write_actions: []

  @states [:requested, :containing, :contained, :scope_resolving, :scope_ready, :failed]

  postgres do
    table("ledger_incident_transitions")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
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
    attribute(:ledger_incident_id, :uuid, allow_nil?: false)
    attribute(:sequence, :integer, allow_nil?: false, constraints: [min: 1])
    attribute(:event_id, :uuid, allow_nil?: false)

    attribute(:from_state, :atom,
      allow_nil?: true,
      constraints: [one_of: @states]
    )

    attribute(:to_state, :atom, allow_nil?: false, constraints: [one_of: @states])
    attribute(:connector_fencing_token, :integer, constraints: [min: 1])
    attribute(:occurred_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:metadata, :map, allow_nil?: false, default: %{})
    create_timestamp(:inserted_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:incident_sequence, [:ledger_incident_id, :sequence])
    identity(:tenant_event, [:tenant_id, :event_id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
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
        :ledger_incident_id,
        :sequence,
        :event_id,
        :from_state,
        :to_state,
        :connector_fencing_token,
        :occurred_at,
        :metadata
      ])
    end

    read :for_incident do
      argument(:ledger_incident_id, :uuid, allow_nil?: false)
      filter(expr(ledger_incident_id == ^arg(:ledger_incident_id)))
      prepare(build(sort: [sequence: :asc]))
    end
  end
end
