# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.FxRevaluationRequest do
  @moduledoc """
  Authenticated operator authority for one manual FX revaluation command.

  The bearer credential is never persisted. This row retains the verified API
  client identity and the immutable command, configuration, release, source,
  generated-entry, and reversal-schedule evidence accepted before posting.
  """

  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "ledger:write"

  postgres do
    table("finance_fx_revaluation_requests")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:api_client_id, :uuid, allow_nil?: false)
    attribute(:api_client_name, :string, allow_nil?: false)
    attribute(:api_client_scopes, {:array, :string}, allow_nil?: false, default: [])
    attribute(:period_end, :date, allow_nil?: false)
    attribute(:reversal_date, :date, allow_nil?: false)
    attribute(:command_key_digest, :string, allow_nil?: false)
    attribute(:command_digest, :string, allow_nil?: false)
    attribute(:config_digest, :string, allow_nil?: false)
    attribute(:release_digest, :string, allow_nil?: false)
    attribute(:authority_digest, :string, allow_nil?: false)
    attribute(:generated_entries_digest, :string, allow_nil?: false)
    attribute(:reversal_schedule_digest, :string, allow_nil?: false)
    attribute(:source_evidence, :map, allow_nil?: false)

    attribute :status, :atom do
      constraints(one_of: [:approved, :processing, :completed, :failed])
      allow_nil?(false)
      default(:approved)
    end

    attribute(:requested_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:approved_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:completed_at, :utc_datetime_usec)
    attribute(:output_digest, :string)
    attribute(:output_evidence, :map)
    attribute(:error, :map)
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_command, [:tenant_id, :api_client_id, :command_key_digest])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id,
      define_attribute?: false
    )

    has_many(:runs, Backfill.Resources.Finance.FxRevaluationRun,
      destination_attribute: :request_id
    )
  end

  actions do
    defaults([:read])

    create :approve do
      primary?(true)

      accept([
        :id,
        :tenant_id,
        :api_client_id,
        :api_client_name,
        :api_client_scopes,
        :period_end,
        :reversal_date,
        :command_key_digest,
        :command_digest,
        :config_digest,
        :release_digest,
        :authority_digest,
        :generated_entries_digest,
        :reversal_schedule_digest,
        :source_evidence,
        :requested_at,
        :approved_at
      ])

      change(set_attribute(:status, :approved))
    end

    update :mark_processing do
      require_atomic?(false)
      accept([])
      change(set_attribute(:status, :processing))
      change(set_attribute(:error, nil))
    end

    update :mark_completed do
      require_atomic?(false)
      accept([:completed_at, :output_digest, :output_evidence])
      change(set_attribute(:status, :completed))
      change(set_attribute(:error, nil))
    end

    update :mark_failed do
      require_atomic?(false)
      accept([:error])
      change(set_attribute(:status, :failed))
    end
  end
end
