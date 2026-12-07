# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ScheduledImportReconcilerWorkerTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.Connectors.{Imports, Registry, Schedules}
  alias Backfill.Domains.{Import, Platform}
  alias Backfill.Platform.ConnectorSyncConcurrencyPolicy
  alias Backfill.Test.BankConnector
  alias Backfill.Workers.{ImportSchedulerWorker, ScheduledImportReconcilerWorker}

  setup do
    original = Application.get_env(:backfill_core, Registry, [])

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("a", 64), source_revision: "reconciler-fixture"}
    ])

    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)
    tenant = tenant_fixture()

    connection =
      Platform.create_connection!(
        %{
          connector: "native_boundary_bank",
          connection_id: "reconcile-#{System.unique_integer([:positive])}",
          label: "Reconciler fixture",
          config: %{"settings" => %{"scenario" => "worker_fixture"}},
          sync_settings: %{"bank_transactions" => %{"enabled" => true, "schedule" => "* * * * *"}}
        },
        tenant: tenant.id,
        authorize?: false
      )

    %{tenant: tenant, connection: connection}
  end

  test "reconciliation creates missing native schedules and preserves their IDs", context do
    assert :ok = ScheduledImportReconcilerWorker.perform(%Oban.Job{args: %{}})
    [first] = scheduled(context.connection)
    assert first.config["source"] == "native_connector"
    assert first.config["nativeConnectionId"] == context.connection.id
    assert :ok = ScheduledImportReconcilerWorker.perform(%Oban.Job{args: %{}})
    assert [%{id: id}] = scheduled(context.connection)
    assert id == first.id
  end

  test "reconciliation repins idle schedules and cancels active work with superseded settings",
       context do
    assert {:ok, 1} = Schedules.reconcile(context.connection)
    [idle] = scheduled(context.connection)

    changed =
      Platform.update_connection!(
        context.connection,
        %{config: %{"settings" => %{"account_id" => "updated"}}},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, 0} = Schedules.reconcile(changed)
    [repinned] = scheduled(changed)
    assert repinned.id == idle.id
    refute repinned.config == idle.config

    due =
      Import.configure_import_schedule!(
        repinned,
        %{next_run_at: DateTime.add(DateTime.utc_now(), -60, :second)},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, claimed} = ImportSchedulerWorker.claim_and_enqueue_import(due)

    changed_again =
      Platform.update_connection!(
        changed,
        %{config: %{"settings" => %{"account_id" => "updated-again"}}},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, 1} = Schedules.reconcile(changed_again)

    assert Import.get_import_job!(claimed.id, tenant: context.tenant.id, authorize?: false).status ==
             :cancelled

    [replacement] = scheduled(changed_again)
    refute replacement.id == claimed.id
  end

  test "disabled connections cancel work and never acquire replacement schedules", context do
    assert {:ok, 1} = Schedules.reconcile(context.connection)
    [original] = scheduled(context.connection)

    Platform.update_connection!(context.connection, %{enabled: false},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert :ok = ScheduledImportReconcilerWorker.perform(%Oban.Job{args: %{}})
    assert [] == scheduled(context.connection)

    assert Import.get_import_job!(original.id, tenant: context.tenant.id, authorize?: false).status ==
             :cancelled
  end

  test "failed occurrences retain their retry authority without overlapping replacement jobs",
       context do
    assert {:ok, 1} = Schedules.reconcile(context.connection)
    [original] = scheduled(context.connection)

    due =
      Import.configure_import_schedule!(
        original,
        %{next_run_at: DateTime.add(DateTime.utc_now(), -60, :second)},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, claimed} = ImportSchedulerWorker.claim_and_enqueue_import(due)

    failed =
      Import.fail_import_job!(claimed, %{last_error: "Temporary provider failure"},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, 0} = Schedules.reconcile(context.connection)

    jobs =
      Import.list_imports_by_connection!(
        context.connection.connector,
        context.connection.connection_id,
        tenant: context.tenant.id,
        authorize?: false
      )

    assert [%{id: id, status: :failed}] = jobs
    assert id == failed.id
  end

  test "malformed schedule values are rejected without partial imports", context do
    invalid =
      Platform.update_connection!(
        context.connection,
        %{sync_settings: %{"bank_transactions" => %{"enabled" => true, "schedule" => 42}}},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:error, :invalid_schedule} = Schedules.reconcile(invalid)
    assert [] == scheduled(invalid)
  end

  test "completing an occurrence creates a distinct job and retains committed page evidence",
       context do
    assert {:ok, 1} = Schedules.reconcile(context.connection)
    [original] = scheduled(context.connection)

    due =
      Import.configure_import_schedule!(
        original,
        %{next_run_at: DateTime.add(DateTime.utc_now(), -60, :second)},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, claimed} = ImportSchedulerWorker.claim_and_enqueue_import(due)
    assert {:ok, running} = ConnectorSyncConcurrencyPolicy.start_import_job(claimed)
    assert {:ok, completed} = Imports.run_import(running, context.tenant)
    assert completed.status == :completed
    assert completed.items_imported == 1
    assert [_page] = completed.config_snapshot["nativePages"]
    [next] = scheduled(context.connection)
    refute next.id == completed.id
    assert next.status == :scheduled
    assert next.items_imported == 0
    refute Map.has_key?(next.config_snapshot, "nativePages")
    persisted = Import.get_import_job!(completed.id, tenant: context.tenant.id, authorize?: false)
    assert persisted.config_snapshot == completed.config_snapshot
    assert persisted.current_cursor == completed.current_cursor
    assert persisted.items_imported == completed.items_imported
  end

  defp scheduled(connection),
    do:
      Import.list_scheduled_for_connection!(connection.connector, connection.connection_id,
        tenant: connection.tenant_id,
        authorize?: false
      )
end
