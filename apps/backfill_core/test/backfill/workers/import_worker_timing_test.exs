# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ImportWorkerTimingTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Platform
  alias Backfill.{Imports, Repo}
  alias Backfill.Workers.ImportWorker

  setup do
    tenant = create_tenant()
    _connection = create_connection(tenant.id, "stripe", "test_conn")
    {:ok, tenant: tenant}
  end

  describe "phase timing helpers" do
    test "record_phase_start/2 and record_phase_end/2 set timestamps and emit telemetry", %{
      tenant: tenant
    } do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      handler_id = "import-phase-test-#{job.id}"
      test_pid = self()

      :telemetry.attach(
        handler_id,
        [:backfill, :import, :phase],
        fn _event, measurements, metadata, _config ->
          send(test_pid, {:phase_event, measurements, metadata})
        end,
        nil
      )

      job = ImportWorker.record_phase_start(job, :fetch)
      assert job.fetch_started_at

      job = ImportWorker.record_phase_end(job, :fetch)
      assert job.fetch_ended_at

      assert_receive {:phase_event, %{duration_ms: duration_ms}, %{phase: :fetch}}, 1_000
      assert is_integer(duration_ms)
      assert duration_ms >= 0

      :telemetry.detach(handler_id)
    end

    test "transform and persist phases can be recorded independently", %{tenant: tenant} do
      {:ok, job, nil} =
        Imports.create_manual_import(tenant.id, "stripe", "test_conn", "invoices", start: false)

      job = ImportWorker.record_phase_start(job, :transform)
      job = ImportWorker.record_phase_end(job, :transform)

      job = ImportWorker.record_phase_start(job, :persist)
      job = ImportWorker.record_phase_end(job, :persist)

      assert job.transform_started_at
      assert job.transform_ended_at
      assert job.persist_started_at
      assert job.persist_ended_at
    end
  end

  # Helper functions (copied from ImportsTest)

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
