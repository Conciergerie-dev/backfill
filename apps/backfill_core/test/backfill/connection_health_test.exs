# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ConnectionHealthTest do
  use Backfill.DataCase
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.AccountsFixtures

  alias Ash
  alias Backfill.{ConnectionHealth, Notifications, Repo, Resources.TenantConnection}

  setup do
    # Create a test tenant
    tenant = Backfill.TenantsFixtures.tenant_fixture()

    # Create test connections
    {:ok, healthy_conn} =
      TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "stripe",
        connection_id: "acct_healthy",
        label: "Healthy Connection",
        config: %{}
      })
      |> Ash.create(tenant: tenant.id)

    {:ok, degraded_conn} =
      TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "stripe",
        connection_id: "acct_degraded",
        label: "Degraded Connection",
        config: %{}
      })
      |> Ash.create(tenant: tenant.id)

    {:ok, unhealthy_conn} =
      TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "quickbooks",
        connection_id: "qbo_unhealthy",
        label: "Unhealthy Connection",
        config: %{}
      })
      |> Ash.create(tenant: tenant.id)

    {:ok, setup_failed_conn} =
      TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "quickbooks",
        connection_id: "qbo_setup_failed",
        label: "Setup Failed Connection",
        config: %{}
      })
      |> Ash.create(tenant: tenant.id)

    %{
      tenant: tenant,
      healthy_conn: healthy_conn,
      degraded_conn: degraded_conn,
      unhealthy_conn: unhealthy_conn,
      setup_failed_conn: setup_failed_conn
    }
  end

  describe "record_success/2" do
    test "sets connection to healthy and resets failures", %{tenant: tenant, healthy_conn: conn} do
      # First, record a success
      updated = ConnectionHealth.record_success(conn, tenant.id)

      assert updated.health_status == :healthy
      assert updated.consecutive_failures == 0
      assert updated.last_sync_error == nil
      assert updated.first_successful_sync_at != nil
    end

    test "sets first_successful_sync_at on first success", %{tenant: tenant, healthy_conn: conn} do
      assert conn.first_successful_sync_at == nil

      updated = ConnectionHealth.record_success(conn, tenant.id)

      assert updated.first_successful_sync_at != nil
    end

    test "preserves first_successful_sync_at on subsequent successes", %{
      tenant: tenant,
      healthy_conn: conn
    } do
      # First success
      updated1 = ConnectionHealth.record_success(conn, tenant.id)
      first_sync_time = updated1.first_successful_sync_at

      # Wait a bit and record another success
      Process.sleep(10)
      updated2 = ConnectionHealth.record_success(updated1, tenant.id)

      # first_successful_sync_at should remain unchanged
      assert DateTime.compare(updated2.first_successful_sync_at, first_sync_time) == :eq
    end

    test "clears error message", %{tenant: tenant, healthy_conn: conn} do
      # Record a failure first
      failed = ConnectionHealth.record_failure(conn, "Test error", tenant.id)
      assert failed.last_sync_error == "Test error"

      # Record success
      updated = ConnectionHealth.record_success(failed, tenant.id)
      assert updated.last_sync_error == nil
    end

    test "notifies tenant users when a connection is restored", %{
      tenant: tenant,
      unhealthy_conn: conn
    } do
      {user, _tenant_user} = add_user_to_tenant(tenant)
      Repo.put_tenant(tenant.id)

      conn = ConnectionHealth.record_success(conn, tenant.id)

      unhealthy =
        Enum.reduce(1..5, conn, fn i, acc ->
          ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
        end)

      restored = ConnectionHealth.record_success(unhealthy, tenant.id)

      assert restored.health_status == :healthy
      {:ok, [notification | _]} = Notifications.list_recent(tenant.id, user.id)
      assert notification.type == "connection_restored"

      assert Enum.any?(all_enqueued(worker: Backfill.Workers.EmailWorker), fn job ->
               job.args["notification_id"] == notification.id
             end)
    end

    test "does not enqueue email when restored from degraded only", %{
      tenant: tenant,
      degraded_conn: conn
    } do
      {user, _tenant_user} = add_user_to_tenant(tenant)
      Repo.put_tenant(tenant.id)

      conn = ConnectionHealth.record_success(conn, tenant.id)

      degraded =
        Enum.reduce(1..3, conn, fn i, acc ->
          ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
        end)

      restored = ConnectionHealth.record_success(degraded, tenant.id)

      assert restored.health_status == :healthy
      {:ok, [notification | _]} = Notifications.list_recent(tenant.id, user.id)
      assert notification.type == "connection_restored"

      refute Enum.any?(all_enqueued(worker: Backfill.Workers.EmailWorker), fn job ->
               job.args["notification_id"] == notification.id
             end)
    end
  end

  describe "record_failure/3" do
    test "increments consecutive failures", %{tenant: tenant, degraded_conn: conn} do
      updated1 = ConnectionHealth.record_failure(conn, "Error 1", tenant.id)
      assert updated1.consecutive_failures == 1

      updated2 = ConnectionHealth.record_failure(updated1, "Error 2", tenant.id)
      assert updated2.consecutive_failures == 2
    end

    test "stores error message", %{tenant: tenant, degraded_conn: conn} do
      updated = ConnectionHealth.record_failure(conn, "Test error message", tenant.id)
      assert updated.last_sync_error == "Test error message"
    end

    test "truncates long error messages", %{tenant: tenant, degraded_conn: conn} do
      long_error = String.duplicate("x", 600)
      updated = ConnectionHealth.record_failure(conn, long_error, tenant.id)

      assert String.length(updated.last_sync_error) == 500
    end

    test "sets status to degraded after 3 failures", %{tenant: tenant, degraded_conn: conn} do
      # Record first successful sync to ensure it's not a setup failure
      conn = ConnectionHealth.record_success(conn, tenant.id)

      conn = ConnectionHealth.record_failure(conn, "Error 1", tenant.id)
      assert conn.health_status == :healthy

      conn = ConnectionHealth.record_failure(conn, "Error 2", tenant.id)
      assert conn.health_status == :healthy

      conn = ConnectionHealth.record_failure(conn, "Error 3", tenant.id)
      assert conn.health_status == :degraded
    end

    test "sets status to unhealthy after 5 failures", %{tenant: tenant, unhealthy_conn: conn} do
      # Record first successful sync to ensure it's not a setup failure
      conn = ConnectionHealth.record_success(conn, tenant.id)

      # Record 5 failures
      Enum.reduce(1..5, conn, fn i, acc ->
        updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
        updated
      end)
      |> then(fn updated ->
        assert updated.health_status == :unhealthy
      end)
    end

    test "emits unhealthy transition telemetry", %{tenant: tenant, unhealthy_conn: conn} do
      handler_id = "test-connection-health-unhealthy-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:backfill, :connection_health, :transition],
        fn event, measurements, metadata, config ->
          send(config.test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        %{test_pid: self()}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      conn = ConnectionHealth.record_success(conn, tenant.id)

      updated =
        Enum.reduce(1..5, conn, fn i, acc ->
          ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id, error_class: :api_error)
        end)

      assert updated.health_status == :unhealthy

      assert_receive {:telemetry_event, [:backfill, :connection_health, :transition], %{count: 1},
                      metadata}

      assert metadata.tenant_id == tenant.id
      assert metadata.connection_id == updated.id
      assert metadata.connection_name == "Unhealthy Connection"
      assert metadata.connector == "quickbooks"
      assert metadata.status == :unhealthy
      assert metadata.consecutive_failures == 5
      assert metadata.last_error_class == "api_error"
    end

    test "sets status to setup_failed when no successful sync", %{
      tenant: tenant,
      setup_failed_conn: conn
    } do
      updated = ConnectionHealth.record_failure(conn, "Setup error", tenant.id)

      assert updated.health_status == :setup_failed
      assert updated.consecutive_failures == 1
      assert updated.first_successful_sync_at == nil
    end

    test "emits setup_failed transition telemetry", %{
      tenant: tenant,
      setup_failed_conn: conn
    } do
      handler_id = "test-connection-health-setup-failed-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:backfill, :connection_health, :transition],
        fn event, measurements, metadata, config ->
          send(config.test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        %{test_pid: self()}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      updated = ConnectionHealth.record_failure(conn, "Setup error", tenant.id)

      assert updated.health_status == :setup_failed

      assert_receive {:telemetry_event, [:backfill, :connection_health, :transition], %{count: 1},
                      metadata}

      assert metadata.connection_id == updated.id
      assert metadata.connection_name == "Setup Failed Connection"
      assert metadata.connector == "quickbooks"
      assert metadata.status == :setup_failed
    end

    test "notifies admins only on setup failure", %{
      tenant: tenant,
      setup_failed_conn: conn
    } do
      {admin, _admin_tu} = add_user_to_tenant(tenant, role: :admin)
      {viewer, _viewer_tu} = add_user_to_tenant(tenant, role: :viewer)
      Repo.put_tenant(tenant.id)

      _updated = ConnectionHealth.record_failure(conn, "Setup error", tenant.id)

      {:ok, [admin_notification | _]} = Notifications.list_recent(tenant.id, admin.id)
      {:ok, viewer_notifications} = Notifications.list_recent(tenant.id, viewer.id)

      assert admin_notification.type == "connection_setup_failed"
      assert viewer_notifications == []
    end
  end

  describe "unhealthy_connections/1" do
    test "returns connections with unhealthy statuses", %{
      tenant: tenant,
      healthy_conn: healthy_conn,
      degraded_conn: degraded_conn,
      unhealthy_conn: unhealthy_conn,
      setup_failed_conn: setup_failed_conn
    } do
      # Set up different health statuses
      _healthy = ConnectionHealth.record_success(healthy_conn, tenant.id)

      degraded_conn = ConnectionHealth.record_success(degraded_conn, tenant.id)

      _degraded =
        Enum.reduce(1..3, degraded_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      unhealthy_conn = ConnectionHealth.record_success(unhealthy_conn, tenant.id)

      _unhealthy =
        Enum.reduce(1..5, unhealthy_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      _setup_failed = ConnectionHealth.record_failure(setup_failed_conn, "Setup error", tenant.id)

      # Query unhealthy connections
      unhealthy = ConnectionHealth.unhealthy_connections(tenant.id)

      # Should return degraded, unhealthy, and setup_failed connections
      assert length(unhealthy) == 3

      connection_ids = Enum.map(unhealthy, & &1.id) |> MapSet.new()
      assert MapSet.member?(connection_ids, degraded_conn.id)
      assert MapSet.member?(connection_ids, unhealthy_conn.id)
      assert MapSet.member?(connection_ids, setup_failed_conn.id)
      refute MapSet.member?(connection_ids, healthy_conn.id)
    end

    test "sorts by consecutive failures descending", %{
      tenant: tenant,
      degraded_conn: conn1,
      unhealthy_conn: conn2
    } do
      # conn1: 3 failures
      conn1 = ConnectionHealth.record_success(conn1, tenant.id)

      _conn1 =
        Enum.reduce(1..3, conn1, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      # conn2: 5 failures
      conn2 = ConnectionHealth.record_success(conn2, tenant.id)

      _conn2 =
        Enum.reduce(1..5, conn2, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      unhealthy = ConnectionHealth.unhealthy_connections(tenant.id)

      # conn2 should come first (more failures)
      assert List.first(unhealthy).consecutive_failures == 5
      assert List.last(unhealthy).consecutive_failures == 3
    end
  end

  describe "setup_failed_connections/1" do
    test "returns only connections that never had successful sync", %{
      tenant: tenant,
      setup_failed_conn: conn
    } do
      _updated = ConnectionHealth.record_failure(conn, "Setup error", tenant.id)

      setup_failed = ConnectionHealth.setup_failed_connections(tenant.id)

      assert length(setup_failed) == 1
      assert List.first(setup_failed).id == conn.id
    end
  end

  describe "degraded_connections/1" do
    test "returns connections that were healthy but are now failing", %{
      tenant: tenant,
      degraded_conn: conn,
      setup_failed_conn: setup_conn
    } do
      # degraded_conn: had successful sync, now failing
      conn = ConnectionHealth.record_success(conn, tenant.id)

      _degraded =
        Enum.reduce(1..3, conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      # setup_conn: never had successful sync
      _setup = ConnectionHealth.record_failure(setup_conn, "Setup error", tenant.id)

      degraded = ConnectionHealth.degraded_connections(tenant.id)

      # Should only return conn (has first_successful_sync_at)
      assert length(degraded) == 1
      assert List.first(degraded).id == conn.id
    end
  end

  describe "count_unhealthy/1" do
    test "counts unhealthy connections correctly", %{
      tenant: tenant,
      healthy_conn: healthy_conn,
      degraded_conn: degraded_conn,
      unhealthy_conn: unhealthy_conn
    } do
      # Set up statuses
      _healthy = ConnectionHealth.record_success(healthy_conn, tenant.id)

      degraded_conn = ConnectionHealth.record_success(degraded_conn, tenant.id)

      _degraded =
        Enum.reduce(1..3, degraded_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      unhealthy_conn = ConnectionHealth.record_success(unhealthy_conn, tenant.id)

      _unhealthy =
        Enum.reduce(1..5, unhealthy_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      assert ConnectionHealth.count_unhealthy(tenant.id) == 2
    end
  end

  describe "health_summary/1" do
    test "returns counts for each health status", %{
      tenant: tenant,
      healthy_conn: healthy_conn,
      degraded_conn: degraded_conn,
      unhealthy_conn: unhealthy_conn,
      setup_failed_conn: setup_failed_conn
    } do
      # Set up different statuses
      _healthy = ConnectionHealth.record_success(healthy_conn, tenant.id)

      degraded_conn = ConnectionHealth.record_success(degraded_conn, tenant.id)

      _degraded =
        Enum.reduce(1..3, degraded_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      unhealthy_conn = ConnectionHealth.record_success(unhealthy_conn, tenant.id)

      _unhealthy =
        Enum.reduce(1..5, unhealthy_conn, fn i, acc ->
          updated = ConnectionHealth.record_failure(acc, "Error #{i}", tenant.id)
          updated
        end)

      _setup = ConnectionHealth.record_failure(setup_failed_conn, "Setup error", tenant.id)

      summary = ConnectionHealth.health_summary(tenant.id)

      assert summary.healthy == 1
      assert summary.degraded == 1
      assert summary.unhealthy == 1
      assert summary.setup_failed == 1
      assert summary.unknown == 0
      assert summary.total == 4
    end

    test "returns zeros when no connections" do
      # Create a fresh tenant with no connections
      tenant = Backfill.TenantsFixtures.tenant_fixture()

      summary = ConnectionHealth.health_summary(tenant.id)

      assert summary.healthy == 0
      assert summary.degraded == 0
      assert summary.unhealthy == 0
      assert summary.setup_failed == 0
      assert summary.unknown == 0
      assert summary.total == 0
    end
  end
end
