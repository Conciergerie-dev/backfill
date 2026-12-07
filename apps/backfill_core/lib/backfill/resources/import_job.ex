# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ImportJob do
  @moduledoc """
  Ash resource for tracking historical and scheduled import operations.

  Import jobs manage bulk data imports from external systems (Stripe, etc.):
  - **Scheduled imports**: Run on a cron schedule to sync recent changes
  - **Historical imports**: One-time backfill of historical data within a date range
  - **Manual imports**: User-triggered imports for specific data

  ## Status Lifecycle

  ```
  scheduled → pending → running → completed (next scheduled occurrence is a new job)
                              ↘ failed
                              ↘ paused → running (resume)
  ```

  ## Usage

      # Create a historical import
      {:ok, job} = Domain.create_import_job(%{
        connector: "stripe",
        connection_id: "conn_123",
        stream: "invoices",
        job_type: "historical",
        start_date: ~U[2024-01-01 00:00:00Z],
        end_date: ~U[2024-12-31 23:59:59Z]
      }, tenant: tenant_id)

      # Start the import
      ImportWorker.new(%{import_job_id: job.id, tenant_id: job.tenant_id}) |> Oban.insert()
  """
  use Ash.Resource,
    domain: Backfill.Domains.Import,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.ImportJobNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Backfill.Connectors.ExecutionLease

  postgres do
    table("import_jobs")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)

    # Job identification
    attribute(:connector, :string, allow_nil?: false)
    attribute(:connection_id, :string, allow_nil?: false)
    attribute(:stream, :string, allow_nil?: false)
    attribute(:connector_version, :string)

    # Job type
    attribute(:job_type, :atom,
      constraints: [one_of: [:scheduled, :historical, :manual]],
      default: :manual,
      allow_nil?: false
    )

    # Status
    attribute(:status, :atom,
      constraints: [
        one_of: [:scheduled, :pending, :running, :paused, :completed, :failed, :cancelled]
      ],
      default: :pending,
      allow_nil?: false
    )

    # Progress tracking
    attribute(:items_imported, :integer, default: 0, allow_nil?: false)
    attribute(:items_failed, :integer, default: 0, allow_nil?: false)
    attribute(:items_skipped, :integer, default: 0, allow_nil?: false)
    attribute(:total_items, :integer)
    attribute(:current_cursor, :string)
    attribute(:progress_percent, :decimal)

    # Time range filters
    attribute(:start_date, :utc_datetime_usec)
    attribute(:end_date, :utc_datetime_usec)

    # Execution tracking
    attribute(:started_at, :utc_datetime_usec)
    attribute(:completed_at, :utc_datetime_usec)
    attribute(:paused_at, :utc_datetime_usec)
    attribute(:execution_token, :uuid)
    attribute(:execution_expires_at, :utc_datetime_usec)

    # Timing breakdown (coarse per-job phase timings)
    attribute(:fetch_started_at, :utc_datetime_usec)
    attribute(:fetch_ended_at, :utc_datetime_usec)
    attribute(:transform_started_at, :utc_datetime_usec)
    attribute(:transform_ended_at, :utc_datetime_usec)
    attribute(:persist_started_at, :utc_datetime_usec)
    attribute(:persist_ended_at, :utc_datetime_usec)

    # Error handling
    attribute(:last_error, :string)
    attribute(:error_count, :integer, default: 0, allow_nil?: false)
    attribute(:max_retries, :integer, default: 3, allow_nil?: false)

    # Configuration
    attribute(:batch_size, :integer, default: 100, allow_nil?: false)
    attribute(:config, :map, default: %{}, allow_nil?: false)
    attribute(:config_snapshot, :map, default: %{}, allow_nil?: false)

    # Scheduling
    attribute(:schedule, :string)
    attribute(:next_run_at, :utc_datetime_usec)
    attribute(:last_run_at, :utc_datetime_usec)
    attribute(:scheduled_for, :utc_datetime_usec)

    # Structured error details for debugging
    attribute(:error_details, :map)

    timestamps(type: :utc_datetime_usec)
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

      accept([
        :connector,
        :connection_id,
        :stream,
        :job_type,
        :status,
        :start_date,
        :end_date,
        :batch_size,
        :config,
        :config_snapshot,
        :schedule,
        :max_retries,
        :scheduled_for
      ])
    end

    update :update do
      primary?(true)

      accept([
        :status,
        :start_date,
        :end_date,
        :items_imported,
        :items_failed,
        :items_skipped,
        :total_items,
        :current_cursor,
        :progress_percent,
        :started_at,
        :completed_at,
        :paused_at,
        :last_error,
        :error_details,
        :error_count,
        :next_run_at,
        :last_run_at,
        :connector_version,
        :config_snapshot,
        :scheduled_for,
        :fetch_started_at,
        :fetch_ended_at,
        :transform_started_at,
        :transform_ended_at,
        :persist_started_at,
        :persist_ended_at
      ])
    end

    update :configure_schedule do
      description(
        "Bind an idle scheduled import to current connector settings and package identity"
      )

      accept([:config, :schedule, :next_run_at, :scheduled_for])
    end

    update :start do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:status, :running)
        |> Ash.Changeset.change_attribute(:started_at, DateTime.utc_now())
        |> Ash.Changeset.change_attribute(:paused_at, nil)
        |> Ash.Changeset.change_attribute(:execution_token, Ecto.UUID.generate())
        |> Ash.Changeset.change_attribute(
          :execution_expires_at,
          ExecutionLease.deadline()
        )
      end)
    end

    update :renew_execution do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        Ash.Changeset.change_attribute(
          changeset,
          :execution_expires_at,
          ExecutionLease.deadline()
        )
      end)
    end

    update :pause do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:status, :paused)
        |> Ash.Changeset.change_attribute(:paused_at, DateTime.utc_now())
      end)
    end

    update :resume do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:status, :pending)
        |> Ash.Changeset.change_attribute(:paused_at, nil)
      end)
    end

    update :complete do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        now = DateTime.utc_now()

        total =
          Ash.Changeset.get_attribute(changeset, :items_imported) +
            Ash.Changeset.get_attribute(changeset, :items_failed) +
            Ash.Changeset.get_attribute(changeset, :items_skipped)

        changeset
        |> Ash.Changeset.change_attribute(:status, :completed)
        |> Ash.Changeset.change_attribute(:completed_at, now)
        |> Ash.Changeset.change_attribute(:last_run_at, now)
        |> Ash.Changeset.change_attribute(:total_items, total)
        |> Ash.Changeset.change_attribute(:progress_percent, Decimal.new(100))
      end)
    end

    update :fail do
      accept([:last_error, :error_details])
      require_atomic?(false)

      change(fn changeset, _context ->
        error_count = Ash.Changeset.get_attribute(changeset, :error_count) + 1

        changeset
        |> Ash.Changeset.change_attribute(:status, :failed)
        |> Ash.Changeset.change_attribute(:error_count, error_count)
        |> Ash.Changeset.change_attribute(:completed_at, DateTime.utc_now())
      end)
    end

    update :cancel do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.change_attribute(:status, :cancelled)
        |> Ash.Changeset.change_attribute(:completed_at, DateTime.utc_now())
      end)
    end

    update :record_progress do
      accept([:current_cursor, :config_snapshot])
      argument(:imported, :integer, default: 0)
      argument(:failed, :integer, default: 0)
      argument(:skipped, :integer, default: 0)
      require_atomic?(false)

      change(fn changeset, context ->
        imported = Ash.Changeset.get_argument(changeset, :imported) || 0
        failed = Ash.Changeset.get_argument(changeset, :failed) || 0
        skipped = Ash.Changeset.get_argument(changeset, :skipped) || 0

        current_imported = Ash.Changeset.get_attribute(changeset, :items_imported)
        current_failed = Ash.Changeset.get_attribute(changeset, :items_failed)
        current_skipped = Ash.Changeset.get_attribute(changeset, :items_skipped)
        total = Ash.Changeset.get_attribute(changeset, :total_items)

        new_imported = current_imported + imported
        new_failed = current_failed + failed
        new_skipped = current_skipped + skipped

        progress =
          if total && total > 0 do
            Decimal.div(Decimal.new(new_imported + new_failed + new_skipped), Decimal.new(total))
            |> Decimal.mult(100)
            |> Decimal.round(2)
          end

        changeset
        |> Ash.Changeset.change_attribute(:items_imported, new_imported)
        |> Ash.Changeset.change_attribute(:items_failed, new_failed)
        |> Ash.Changeset.change_attribute(:items_skipped, new_skipped)
        |> Ash.Changeset.change_attribute(:progress_percent, progress)
      end)
    end

    read :pending_scheduled do
      argument(:as_of, :utc_datetime_usec,
        allow_nil?: false,
        default: &DateTime.utc_now/0
      )

      filter(expr(status == :scheduled and not is_nil(schedule) and next_run_at <= ^arg(:as_of)))
    end

    read :by_connection do
      argument(:connector, :string, allow_nil?: false)
      argument(:connection_id, :string, allow_nil?: false)

      filter(expr(connector == ^arg(:connector) and connection_id == ^arg(:connection_id)))
    end

    read :scheduled_for_connection do
      argument(:connector, :string, allow_nil?: false)
      argument(:connection_id, :string, allow_nil?: false)

      filter(
        expr(
          connector == ^arg(:connector) and
            connection_id == ^arg(:connection_id) and
            job_type == :scheduled and
            status in [:scheduled, :pending, :running, :paused]
        )
      )
    end
  end
end
