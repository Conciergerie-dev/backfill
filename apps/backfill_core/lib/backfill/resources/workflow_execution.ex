# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.WorkflowExecution do
  @moduledoc """
  Ash resource for tracking individual workflow step executions.

  Records execution metadata, timing, and status for observability and debugging.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Workflow,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("workflow_executions")
    repo(Backfill.Repo)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:workflow, :string, allow_nil?: false)
    attribute(:step, :string, allow_nil?: false)
    attribute(:status, :string, allow_nil?: false)
    attribute(:started_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:finished_at, :utc_datetime_usec)
    attribute(:error, :map)
    attribute(:tenant_id, :uuid)
    attribute(:document_id, :uuid)
    attribute(:document_version_id, :uuid)
    timestamps(type: :utc_datetime_usec)
  end

  actions do
    defaults([:read])

    create :create do
      accept([
        :workflow,
        :step,
        :status,
        :started_at,
        :finished_at,
        :error,
        :tenant_id,
        :document_id,
        :document_version_id
      ])
    end

    update :update do
      accept([
        :status,
        :finished_at,
        :error,
        :document_id,
        :document_version_id
      ])
    end
  end
end
