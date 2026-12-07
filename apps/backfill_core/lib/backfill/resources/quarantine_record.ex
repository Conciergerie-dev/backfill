# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.QuarantineRecord do
  @moduledoc """
  Ash resource for quarantined payloads that failed validation or processing.

  Stores failed workflow payloads with error details for manual review and retry.
  Supports status tracking: open → investigating → resolved/failed.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Import,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset
  alias Backfill.Inbox.TaskGenerator
  alias Backfill.Webhooks
  alias Backfill.Webhooks.Events

  postgres do
    table("quarantine_records")
    repo(Backfill.Repo)

    custom_indexes do
      index([:tenant_id, :workflow, :reason, :payload_hash],
        name: "quarantine_records_active_payload_hash_index",
        unique: true,
        where: "status IN ('open', 'investigating') AND payload_hash IS NOT NULL"
      )
    end
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
    global?(true)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:workflow, :string, allow_nil?: false)
    attribute(:reason, :string, allow_nil?: false)
    attribute(:details, :map)
    attribute(:payload, :map, allow_nil?: false)
    attribute(:occurrence_count, :integer, allow_nil?: false, default: 1)
    attribute(:last_seen_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0)
    attribute(:payload_hash, :string)

    attribute :status, :atom do
      constraints(one_of: [:open, :investigating, :resolved, :failed])
      default(:open)
      allow_nil?(false)
    end

    attribute(:resolved_at, :utc_datetime_usec)
    attribute(:resolved_by, :string)
    attribute(:resolution, :string)
    attribute(:tenant_id, :uuid)
    attribute(:import_job_id, :uuid)
    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to :import_job, Backfill.Resources.ImportJob do
      source_attribute(:import_job_id)
      allow_nil?(true)
    end
  end

  actions do
    defaults([:read])

    create :create do
      primary?(true)

      accept([
        :workflow,
        :reason,
        :details,
        :payload,
        :status,
        :tenant_id,
        :import_job_id,
        :payload_hash
      ])

      change(set_attribute(:last_seen_at, &DateTime.utc_now/0))
      change(&dispatch_created_event/2)
    end

    read :list do
      argument(:status, :atom)
      argument(:workflow, :string)
      argument(:tenant_id, :uuid)
      argument(:import_job_id, :uuid)

      filter(
        expr do
          (is_nil(^arg(:status)) or status == ^arg(:status)) and
            (is_nil(^arg(:workflow)) or workflow == ^arg(:workflow)) and
            (is_nil(^arg(:tenant_id)) or tenant_id == ^arg(:tenant_id)) and
            (is_nil(^arg(:import_job_id)) or import_job_id == ^arg(:import_job_id))
        end
      )
    end

    update :resolve do
      require_atomic?(false)
      accept([:resolved_by, :resolution])

      change(set_attribute(:status, :resolved))
      change(set_attribute(:resolved_at, &DateTime.utc_now/0))
    end

    update :mark_investigating do
      require_atomic?(false)
      change(set_attribute(:status, :investigating))
    end

    update :mark_failed do
      require_atomic?(false)
      accept([:resolved_by, :resolution])

      change(set_attribute(:status, :failed))
      change(set_attribute(:resolved_at, &DateTime.utc_now/0))
    end

    update :record_retry_attempt do
      require_atomic?(false)
      accept([:details])
    end

    update :record_recurrence do
      change(atomic_update(:occurrence_count, expr(occurrence_count + 1)))
      change(atomic_update(:last_seen_at, expr(now())))
    end
  end

  defp dispatch_created_event(changeset, _context) do
    Changeset.after_action(changeset, fn _changeset, record ->
      case record.tenant_id do
        tenant_id when is_binary(tenant_id) ->
          # Dispatch extension event
          payload = Events.quarantine_record_payload(record)

          Webhooks.dispatch_event(
            tenant_id,
            "quarantine_record.created",
            payload,
            Events.idempotency_key("quarantine_record.created", record)
          )

          # Auto-create inbox task for this quarantine record
          TaskGenerator.create_from_quarantine(record, tenant_id: tenant_id)

          {:ok, record}

        _ ->
          {:ok, record}
      end
    end)
  end
end
