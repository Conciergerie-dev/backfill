# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ImportsTest do
  @moduledoc """
  Tests for the Imports context module and ImportJob resource.
  """
  use Backfill.DataCase, async: false

  alias Backfill.Domains.{Import, Platform}
  alias Backfill.{Imports, Repo}

  setup do
    tenant = create_tenant()
    connection = create_connection(tenant.id, "stripe", "test_conn")
    {:ok, tenant: tenant, connection: connection}
  end

  describe "create_manual_import/5" do
    test "creates a manual import job without starting", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      assert job.connector == "stripe"
      assert job.connection_id == "test_conn"
      assert job.stream == "invoices"
      assert job.job_type == :manual
      assert job.status == :pending
      assert job.items_imported == 0
      assert job.batch_size == 100
      assert job.config_snapshot["connector"] == "stripe"
      assert job.config_snapshot["stream"] == "invoices"
      assert to_string(job.config_snapshot["job_type"]) == "manual"
      assert Map.has_key?(job.config_snapshot, "requested_at")
    end

    test "uses custom batch size", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(
          tenant.id,
          "stripe",
          "test_conn",
          "invoices",
          start: false,
          batch_size: 50
        )

      assert job.batch_size == 50
    end
  end

  describe "create_historical_import/5" do
    test "creates a historical import with date range", %{tenant: tenant} do
      start_date = ~U[2024-01-01 00:00:00Z]
      end_date = ~U[2024-06-30 23:59:59Z]

      {:ok, job, nil} =
        Imports.create_historical_import(
          tenant.id,
          "stripe",
          "test_conn",
          "invoices",
          start_date: start_date,
          end_date: end_date,
          start: false
        )

      assert job.job_type == :historical
      assert DateTime.compare(job.start_date, start_date) == :eq
      assert DateTime.compare(job.end_date, end_date) == :eq
      assert to_string(job.config_snapshot["job_type"]) == "historical"
      assert job.config_snapshot["start_date"] == DateTime.to_iso8601(start_date)
      assert job.config_snapshot["end_date"] == DateTime.to_iso8601(end_date)
    end

    test "requires start_date", %{tenant: tenant} do
      assert_raise KeyError, fn ->
        Imports.create_historical_import(
          tenant.id,
          "stripe",
          "test_conn",
          "invoices",
          start: false
        )
      end
    end
  end

  describe "create_scheduled_import/5" do
    test "creates a scheduled import with cron expression", %{tenant: tenant} do
      {:ok, job} =
        Imports.create_scheduled_import(
          tenant.id,
          "stripe",
          "test_conn",
          "invoices",
          schedule: "0 * * * *"
        )

      assert job.job_type == :scheduled
      assert job.schedule == "0 * * * *"
      assert not is_nil(job.scheduled_for)
      assert to_string(job.config_snapshot["job_type"]) == "scheduled"
    end

    test "rejects invalid cron expression", %{tenant: tenant} do
      assert {:error, _} =
               Imports.create_scheduled_import(
                 tenant.id,
                 "stripe",
                 "test_conn",
                 "invoices",
                 schedule: "invalid cron"
               )
    end
  end

  describe "pause_import/2 and resume_import/2" do
    test "pauses and resumes an import", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      # Start it first
      Repo.put_tenant(tenant.id)
      {:ok, started} = Import.start_import_job(job, tenant: tenant.id)
      assert started.status == :running

      # Pause it
      {:ok, paused} = Imports.pause_import(job.id, tenant.id, authorize?: false)
      assert paused.status == :paused
      assert not is_nil(paused.paused_at)

      # Resume it
      Repo.put_tenant(tenant.id)
      {:ok, resumed} = Import.resume_import_job(paused, tenant: tenant.id)
      assert resumed.status == :pending
      assert is_nil(resumed.paused_at)
    end
  end

  describe "cancel_import/2" do
    test "cancels an import", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      {:ok, cancelled} = Imports.cancel_import(job.id, tenant.id, authorize?: false)
      assert cancelled.status == :cancelled
      assert not is_nil(cancelled.completed_at)
    end
  end

  describe "get_import/2" do
    test "returns import job by id", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      {:ok, found} = Imports.get_import(job.id, tenant.id)
      assert found.id == job.id
    end

    test "returns error for non-existent job", %{tenant: tenant} do
      assert {:error, :not_found} =
               Imports.get_import(Ecto.UUID.generate(), tenant.id)
    end
  end

  describe "ImportJob resource actions" do
    test "start action sets started_at", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      Repo.put_tenant(tenant.id)
      {:ok, started} = Import.start_import_job(job, tenant: tenant.id)

      assert started.status == :running
      assert not is_nil(started.started_at)
    end

    test "complete action sets completed_at and progress", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      Repo.put_tenant(tenant.id)
      {:ok, started} = Import.start_import_job(job, tenant: tenant.id)
      {:ok, completed} = Import.complete_import_job(started, tenant: tenant.id)

      assert completed.status == :completed
      assert not is_nil(completed.completed_at)
      assert Decimal.eq?(completed.progress_percent, Decimal.new(100))
    end

    test "fail action increments error count", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      Repo.put_tenant(tenant.id)
      {:ok, started} = Import.start_import_job(job, tenant: tenant.id)

      {:ok, failed} =
        Import.fail_import_job(started, %{last_error: "Test error"}, tenant: tenant.id)

      assert failed.status == :failed
      assert failed.error_count == 1
      assert failed.last_error == "Test error"
    end

    test "record_progress updates counts", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      # Set total for progress calculation
      Repo.put_tenant(tenant.id)

      {:ok, job} =
        job
        |> Ash.Changeset.for_update(:update, %{total_items: 100})
        |> Ash.update(tenant: tenant.id)

      # Record progress
      {:ok, updated} =
        Import.record_import_progress(
          job,
          %{imported: 10, failed: 2, skipped: 1, current_cursor: "inv_123"},
          tenant: tenant.id
        )

      assert updated.items_imported == 10
      assert updated.items_failed == 2
      assert updated.items_skipped == 1
      assert updated.current_cursor == "inv_123"
      # Progress: (10 + 2 + 1) / 100 * 100 = 13%
      assert Decimal.eq?(updated.progress_percent, Decimal.new("13.00"))
    end
  end

  describe "TenantSyncCursor" do
    test "creates and retrieves sync cursor", %{tenant: tenant} do
      Repo.put_tenant(tenant.id)

      {:ok, cursor} =
        Import.create_sync_cursor(
          %{
            connector: "stripe",
            connection_id: "test_conn",
            stream: "invoices",
            cursor_value: "inv_123"
          },
          tenant: tenant.id
        )

      assert cursor.connector == "stripe"
      assert cursor.cursor_value == "inv_123"

      # Retrieve it
      {:ok, [found]} =
        Import.get_sync_cursor("stripe", "test_conn", "invoices", tenant: tenant.id)

      assert found.id == cursor.id
    end

    test "advances cursor with timestamp", %{tenant: tenant} do
      Repo.put_tenant(tenant.id)

      {:ok, cursor} =
        Import.create_sync_cursor(
          %{
            connector: "stripe",
            connection_id: "test_conn",
            stream: "invoices"
          },
          tenant: tenant.id
        )

      assert is_nil(cursor.cursor_value)
      assert is_nil(cursor.last_synced_at)

      {:ok, advanced} =
        Import.advance_sync_cursor(cursor, %{cursor_value: "inv_456"}, tenant: tenant.id)

      assert advanced.cursor_value == "inv_456"
      assert not is_nil(advanced.last_synced_at)
    end

    test "resets cursor", %{tenant: tenant} do
      Repo.put_tenant(tenant.id)

      {:ok, cursor} =
        Import.create_sync_cursor(
          %{
            connector: "stripe",
            connection_id: "test_conn",
            stream: "invoices",
            cursor_value: "inv_123",
            state: %{"page" => 5}
          },
          tenant: tenant.id
        )

      {:ok, reset} = Import.reset_sync_cursor(cursor, tenant: tenant.id)

      assert is_nil(reset.cursor_value)
      assert reset.state == %{}
    end
  end

  # Helper functions

  defp create_tenant, do: Backfill.TenantsFixtures.tenant_fixture()

  defp create_connection(tenant_id, connector, connection_id) do
    Repo.put_tenant(tenant_id)

    connection =
      Platform.create_connection!(
        %{connector: connector, connection_id: connection_id, label: "Test Connection"},
        tenant: tenant_id,
        authorize?: false
      )

    connection
  end
end
