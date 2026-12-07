# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AuditTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import ExUnit.CaptureLog

  alias Backfill.Audit
  alias Backfill.Audit.ActivityTimeline
  alias Backfill.Domains.Platform

  setup do
    {user, tenant, _tenant_user, actor} = Backfill.AccountsFixtures.admin_fixture()
    Backfill.Repo.put_tenant(tenant.id)

    on_exit(fn -> Backfill.Repo.clear_tenant() end)

    {:ok, user: user, tenant: tenant, actor: actor}
  end

  # ============================================================================
  # AuditLog CRUD
  # ============================================================================

  describe "audit event creation" do
    test "creates audit event with all fields", %{tenant: tenant, user: user} do
      attrs = %{
        tenant_id: tenant.id,
        actor_type: "user",
        actor_id: user.id,
        actor_label: user.email,
        action: "invoice.create",
        resource_type: "invoice",
        resource_id: Ecto.UUID.generate(),
        summary: "Created invoice INV-001",
        metadata: %{"amount" => "100.00"},
        ip_address: "192.168.1.1"
      }

      {:ok, event} = Platform.create_audit_log(attrs, authorize?: false)

      assert event.action == "invoice.create"
      assert event.actor_type == "user"
      assert event.actor_id == user.id
      assert event.actor_label == user.email
      assert event.summary == "Created invoice INV-001"
      assert event.ip_address == "192.168.1.1"
      assert event.metadata == %{"amount" => "100.00"}
      assert event.inserted_at
    end

    test "creates audit event with minimal fields", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        actor_type: "system",
        action: "settings.updated",
        summary: "Updated settings"
      }

      {:ok, event} = Platform.create_audit_log(attrs, authorize?: false)

      assert event.actor_type == "system"
      assert event.actor_id == nil
      assert event.ip_address == nil
      assert event.metadata == %{}
    end
  end

  # ============================================================================
  # Audit.log_async/1
  # ============================================================================

  describe "Audit.log_async/1" do
    test "logs and returns ok when enqueueing raises", %{tenant: tenant} do
      log =
        capture_log(fn ->
          assert :ok =
                   Audit.log_async(%{
                     tenant_id: tenant.id,
                     actor_type: "system",
                     action: "invoice.create",
                     summary: "Created invoice",
                     metadata: %{invalid: fn -> :not_json end}
                   })
        end)

      assert log =~ "Audit log enqueue failed"
      assert log =~ "action=\"invoice.create\""
      assert log =~ "tenant_id=\"#{tenant.id}\""
      assert log =~ "Protocol.UndefinedError"
    end
  end

  # ============================================================================
  # Audit.log/2
  # ============================================================================

  describe "Audit.log/2" do
    test "enqueues audit log via Oban", %{tenant: tenant, user: user} do
      Audit.log(tenant.id, %{
        actor_type: "user",
        actor_id: user.id,
        actor_label: user.email,
        action: "settings.general_updated",
        resource_type: "tenant",
        resource_id: tenant.id,
        summary: "Updated company settings"
      })

      assert_enqueued(worker: Backfill.Workers.AuditLogWorker)

      # Drain the queue to execute jobs (includes fixture-triggered notifier jobs)
      %{success: n} = Oban.drain_queue(queue: :audit)
      assert n >= 1

      {:ok, logs} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          authorize?: false
        )

      assert Enum.any?(logs, &(&1.action == "settings.general_updated"))
    end

    test "defaults actor_type to system", %{tenant: tenant} do
      Audit.log(tenant.id, %{
        action: "batch.completed",
        summary: "Batch processing completed"
      })

      %{success: n} = Oban.drain_queue(queue: :audit)
      assert n >= 1

      {:ok, logs} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          authorize?: false
        )

      log = Enum.find(logs, &(&1.action == "batch.completed"))
      assert log.actor_type == "system"
    end
  end

  # ============================================================================
  # Filtering
  # ============================================================================

  describe "list_for_tenant filtering" do
    setup %{tenant: tenant, user: user} do
      events = [
        %{
          tenant_id: tenant.id,
          actor_type: "user",
          actor_id: user.id,
          action: "invoice.create",
          resource_type: "invoice",
          summary: "Created invoice"
        },
        %{
          tenant_id: tenant.id,
          actor_type: "user",
          actor_id: user.id,
          action: "customer.update",
          resource_type: "customer",
          summary: "Updated customer"
        },
        %{
          tenant_id: tenant.id,
          actor_type: "system",
          action: "settings.accounting_updated",
          resource_type: "tenant",
          summary: "Updated accounting settings"
        }
      ]

      for attrs <- events do
        {:ok, _} = Platform.create_audit_log(attrs, authorize?: false)
      end

      :ok
    end

    test "filters by action using contains", %{tenant: tenant} do
      {:ok, events} =
        Platform.list_audit_logs(
          %{action_filter: "invoice.create", resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          authorize?: false
        )

      assert length(events) == 1
      assert hd(events).action == "invoice.create"
    end

    test "filters by resource_type", %{tenant: tenant} do
      {:ok, events} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: "customer", actor_id_filter: nil},
          tenant: tenant.id,
          authorize?: false
        )

      assert length(events) == 1
      assert hd(events).resource_type == "customer"
    end

    test "returns all events with no filters", %{tenant: tenant} do
      {:ok, events} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          authorize?: false
        )

      # 3 events created in setup + 1 from admin_fixture (TenantUser creation triggers notifier)
      assert length(events) >= 3
    end
  end

  describe "list_for_resource" do
    test "returns events for a specific resource", %{tenant: tenant, user: user} do
      resource_id = Ecto.UUID.generate()

      {:ok, _} =
        Platform.create_audit_log(
          %{
            tenant_id: tenant.id,
            actor_type: "user",
            actor_id: user.id,
            action: "invoice.create",
            resource_type: "invoice",
            resource_id: resource_id,
            summary: "Created invoice"
          },
          authorize?: false
        )

      # Create another event for a different resource
      {:ok, _} =
        Platform.create_audit_log(
          %{
            tenant_id: tenant.id,
            actor_type: "user",
            action: "invoice.create",
            resource_type: "invoice",
            resource_id: Ecto.UUID.generate(),
            summary: "Created another invoice"
          },
          authorize?: false
        )

      {:ok, events} =
        Platform.list_audit_logs_for_resource("invoice", resource_id,
          tenant: tenant.id,
          authorize?: false
        )

      assert length(events) == 1
      assert hd(events).resource_id == resource_id
    end
  end

  # ============================================================================
  # Authorization
  # ============================================================================

  describe "authorization" do
    test "admin can read audit events", %{tenant: tenant, actor: actor} do
      {:ok, _} =
        Platform.create_audit_log(
          %{
            tenant_id: tenant.id,
            actor_type: "system",
            action: "test.create",
            summary: "Test event"
          },
          authorize?: false
        )

      {:ok, events} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          actor: actor
        )

      assert events != []
    end

    test "member can read audit events", %{tenant: tenant} do
      {_user, _tenant, _tu, member_actor} =
        Backfill.AccountsFixtures.member_fixture(%{tenant: tenant})

      {:ok, _} =
        Platform.create_audit_log(
          %{
            tenant_id: tenant.id,
            actor_type: "system",
            action: "test.create",
            summary: "Test event"
          },
          authorize?: false
        )

      {:ok, events} =
        Platform.list_audit_logs(
          %{action_filter: nil, resource_type_filter: nil, actor_id_filter: nil},
          tenant: tenant.id,
          actor: member_actor
        )

      assert events != []
    end
  end

  # ============================================================================
  # ActivityTimeline
  # ============================================================================

  describe "ActivityTimeline.build/2" do
    test "merges audit events and versions chronologically" do
      now = DateTime.utc_now()
      earlier = DateTime.add(now, -60, :second)
      earliest = DateTime.add(now, -120, :second)

      audit_events = [
        %{inserted_at: now, summary: "Latest action", action: "invoice.update"},
        %{inserted_at: earliest, summary: "First action", action: "invoice.create"}
      ]

      versions = [
        %{inserted_at: earlier, version_type: :update, changes: %{"status" => "paid"}}
      ]

      timeline = ActivityTimeline.build(audit_events, versions)

      assert length(timeline) == 3
      assert Enum.at(timeline, 0).type == :audit
      assert Enum.at(timeline, 0).summary == "Latest action"
      assert Enum.at(timeline, 1).type == :version
      assert Enum.at(timeline, 2).type == :audit
      assert Enum.at(timeline, 2).summary == "First action"
    end

    test "handles empty inputs" do
      assert ActivityTimeline.build([], []) == []
    end

    test "generates version summaries with changed fields" do
      versions = [
        %{
          inserted_at: DateTime.utc_now(),
          version_type: :update,
          changes: %{
            "field_changes" => [
              %{"field" => "status", "old" => "draft", "new" => "open"},
              %{"field" => "total_amount", "old" => "100", "new" => "125"}
            ],
            "counts" => %{"lines_added" => 1}
          }
        }
      ]

      [item] = ActivityTimeline.build([], versions)

      assert item.type == :version
      assert item.summary == "Record updated from source: status, total_amount"
    end

    test "generates initial version summary" do
      versions = [
        %{inserted_at: DateTime.utc_now(), version_type: :initial, changes: nil}
      ]

      [item] = ActivityTimeline.build([], versions)

      assert item.summary == "Record created from source"
    end

    test "uses recorded_at for version chronology" do
      version_time = ~U[2026-04-01 12:00:00Z]
      inserted_later = ~U[2026-04-02 12:00:00Z]

      audit_events = [
        %{inserted_at: ~U[2026-04-01 18:00:00Z], summary: "Audit event"}
      ]

      versions = [
        %{
          id: "v1",
          recorded_at: version_time,
          inserted_at: inserted_later,
          version_type: :initial
        }
      ]

      [audit_item, version_item] = ActivityTimeline.build(audit_events, versions)

      assert audit_item.type == :audit
      assert version_item.type == :version
      assert version_item.timestamp == version_time
    end

    test "numbers lineage oldest to newest but renders tied version timestamps newest first" do
      timestamp = ~U[2026-04-01 12:00:00Z]

      versions = [
        %{id: "v2", parent_version_id: "v1", recorded_at: timestamp, version_type: :update},
        %{id: "v3", parent_version_id: "v2", recorded_at: timestamp, version_type: :update},
        %{id: "v1", parent_version_id: nil, recorded_at: timestamp, version_type: :initial}
      ]

      timeline = ActivityTimeline.build([], versions)

      assert Enum.map(timeline, & &1.data.id) == ["v3", "v2", "v1"]
      assert Enum.map(timeline, & &1.version_number) == [3, 2, 1]
    end
  end
end
