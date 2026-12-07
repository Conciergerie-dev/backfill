# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.LedgerCI do
  @moduledoc """
  Tenant-scoped provenance and forward-correction records.

  LedgerCI runs inside the standard Backfill deployment. This domain retains
  immutable mutation attribution plus connector-incident containment and
  correction state; it has no environment or infrastructure lifecycle.
  """

  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    resource(Backfill.Resources.LedgerMutationGroup)
    resource(Backfill.Resources.CanonicalMutation)

    resource Backfill.Resources.LedgerIncident do
      define(:request_incident, action: :create)
      define(:get_incident, action: :read, get_by: [:id])
      define(:list_incidents, action: :read)
      define(:mark_incident_containing, action: :contain)
      define(:mark_incident_contained, action: :contained)
      define(:start_incident_scope_resolution, action: :resolve_scope)
      define(:mark_incident_scope_ready, action: :scope_ready)
      define(:mark_incident_failed, action: :fail)
    end

    resource Backfill.Resources.LedgerIncidentTransition do
      define(:create_incident_transition, action: :create)

      define(:list_incident_transitions,
        action: :for_incident,
        args: [:ledger_incident_id]
      )
    end

    resource Backfill.Resources.ConnectorContainmentTransition do
      define(:create_connector_containment_transition, action: :create)

      define(:list_connector_containment_transitions,
        action: :for_connection,
        args: [:connector_connection_id]
      )
    end
  end
end
