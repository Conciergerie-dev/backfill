# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ImportSchedulerWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.TenantsFixtures

  alias Backfill.Connectors.{Imports, Registry, Schedules}
  alias Backfill.Domains.{Import, Platform}
  alias Backfill.Test.BankConnector
  alias Backfill.Workers.{ImportSchedulerWorker, ImportWorker}

  setup do
    original = Application.get_env(:backfill_core, Registry, [])

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("a", 64), source_revision: "scheduler-fixture"}
    ])

    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)
    %{tenant: tenant_fixture()}
  end

  test "enqueues only due native occurrences and claims a stale job struct once", %{
    tenant: tenant
  } do
    connection = connection(tenant)
    future_connection = connection(tenant)
    due = scheduled(connection, -60)
    future = scheduled(future_connection, 3600)

    assert :ok = ImportSchedulerWorker.perform(%Oban.Job{args: %{}})
    assert_enqueued(worker: ImportWorker, args: %{import_job_id: due.id, tenant_id: tenant.id})
    refute_enqueued(worker: ImportWorker, args: %{import_job_id: future.id, tenant_id: tenant.id})
    assert :already_claimed = ImportSchedulerWorker.claim_and_enqueue_import(due)
    assert length(all_enqueued(worker: ImportWorker)) == 1
    assert Import.get_import_job!(due.id, tenant: tenant.id, authorize?: false).status == :pending
  end

  test "defers scheduled work while the connection concurrency slot is occupied", %{
    tenant: tenant
  } do
    connection = connection(tenant)
    due = scheduled(connection, -60)

    assert {:ok, _manual, nil} =
             Imports.enqueue(tenant.id, connection.id, "bank_transactions", start: false)

    now = DateTime.utc_now()

    assert :deferred = ImportSchedulerWorker.claim_and_enqueue_import(due, now)
    deferred = Import.get_import_job!(due.id, tenant: tenant.id, authorize?: false)
    assert deferred.status == :scheduled
    assert DateTime.compare(deferred.next_run_at, now) == :gt
    refute_enqueued(worker: ImportWorker, args: %{import_job_id: due.id, tenant_id: tenant.id})
  end

  test "cancels due work if its connection is disabled or its pinned settings change", %{
    tenant: tenant
  } do
    for attrs <- [%{enabled: false}, %{config: %{"settings" => %{"account_id" => "changed"}}}] do
      connection = connection(tenant)
      due = scheduled(connection, -60)
      Platform.update_connection!(connection, attrs, tenant: tenant.id, authorize?: false)

      assert {:error, :connection_or_implementation_changed} =
               ImportSchedulerWorker.claim_and_enqueue_import(due)

      assert Import.get_import_job!(due.id, tenant: tenant.id, authorize?: false).status ==
               :cancelled

      refute_enqueued(worker: ImportWorker, args: %{import_job_id: due.id, tenant_id: tenant.id})
    end
  end

  defp connection(tenant) do
    Platform.create_connection!(
      %{
        connector: "native_boundary_bank",
        connection_id: "schedule-#{System.unique_integer([:positive])}",
        label: "Scheduled fixture",
        sync_settings: %{"bank_transactions" => %{"enabled" => true, "schedule" => "* * * * *"}}
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp scheduled(connection, seconds) do
    assert {:ok, 1} = Schedules.reconcile(connection)

    [job] =
      Import.list_scheduled_for_connection!(connection.connector, connection.connection_id,
        tenant: connection.tenant_id,
        authorize?: false
      )

    {:ok, registrations} = Registry.configured()
    registration = Map.fetch!(registrations, connection.connector)
    [definition] = registration.descriptor.streams

    current =
      Platform.get_connection!(connection.id, tenant: connection.tenant_id, authorize?: false)

    assert job.config == Imports.config_for(current, registration, definition)

    Import.configure_import_schedule!(
      job,
      %{next_run_at: DateTime.add(DateTime.utc_now(), seconds, :second)},
      tenant: connection.tenant_id,
      authorize?: false
    )
  end
end
