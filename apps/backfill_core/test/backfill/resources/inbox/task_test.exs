# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Inbox.TaskTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Inbox
  alias Backfill.TenantsFixtures

  describe "create_task/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      %{tenant: tenant}
    end

    test "creates task with required fields", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        task_type: :uncategorized_transaction,
        title: "Categorize Amazon purchase",
        description: "$42.50 on Jan 10, 2026"
      }

      assert {:ok, task} = Inbox.create_task(attrs, tenant: tenant.id)

      assert task.id != nil
      assert task.task_type == :uncategorized_transaction
      assert task.status == :open
      assert task.priority == :normal
      assert task.title == "Categorize Amazon purchase"
    end

    test "creates task with all fields", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        task_type: :import_error,
        status: :open,
        priority: :high,
        title: "Import failed",
        description: "CSV import failed due to invalid date format",
        source_type: "quarantine_record",
        source_id: Ecto.UUID.generate(),
        metadata: %{"error_type" => "date_parse_error"}
      }

      assert {:ok, task} = Inbox.create_task(attrs, tenant: tenant.id)

      assert task.priority == :high
      assert task.source_type == "quarantine_record"
      assert task.metadata["error_type"] == "date_parse_error"
    end

    test "validates task_type constraint", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        task_type: :invalid_type,
        title: "Test"
      }

      assert {:error, _} = Inbox.create_task(attrs, tenant: tenant.id)
    end

    test "validates priority constraint", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        task_type: :ai_question,
        priority: :invalid,
        title: "Test"
      }

      assert {:error, _} = Inbox.create_task(attrs, tenant: tenant.id)
    end
  end

  describe "get_task/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      {:ok, task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :uncategorized_transaction,
            title: "Test task"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, task: task}
    end

    test "retrieves task by id", %{tenant: tenant, task: task} do
      assert {:ok, found} = Inbox.get_task(task.id, tenant: tenant.id)
      assert found.id == task.id
      assert found.title == "Test task"
    end

    test "returns error for non-existent task", %{tenant: tenant} do
      assert {:error, _} = Inbox.get_task(Ecto.UUID.generate(), tenant: tenant.id)
    end
  end

  describe "get_task_for_source/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      source_id = Ecto.UUID.generate()

      {:ok, task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :uncategorized_transaction,
            title: "Transaction task",
            source_type: "bank_transaction",
            source_id: source_id
          },
          tenant: tenant.id
        )

      %{tenant: tenant, task: task, source_id: source_id}
    end

    test "finds task by source", %{tenant: tenant, task: task, source_id: source_id} do
      assert {:ok, found} =
               Inbox.get_task_for_source("bank_transaction", source_id, tenant: tenant.id)

      assert found.id == task.id
    end

    test "returns nil for non-existent source", %{tenant: tenant} do
      assert {:ok, nil} =
               Inbox.get_task_for_source("bank_transaction", Ecto.UUID.generate(),
                 tenant: tenant.id
               )
    end
  end

  describe "resolve_task/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      {:ok, task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :uncategorized_transaction,
            title: "Test task"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, task: task}
    end

    test "resolves task with notes", %{tenant: tenant, task: task} do
      assert {:ok, resolved} =
               Inbox.resolve_task(task, %{resolution_notes: "Categorized as office supplies"},
                 tenant: tenant.id
               )

      assert resolved.status == :resolved
      assert resolved.resolution_type == :completed
      assert resolved.resolution_notes == "Categorized as office supplies"
      assert resolved.resolved_at != nil
    end
  end

  describe "dismiss_task/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      {:ok, task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :import_error,
            title: "Test task"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, task: task}
    end

    test "dismisses task", %{tenant: tenant, task: task} do
      assert {:ok, dismissed} =
               Inbox.dismiss_task(task, %{resolution_notes: "Duplicate"}, tenant: tenant.id)

      assert dismissed.status == :dismissed
      assert dismissed.resolution_type == :dismissed
    end
  end

  describe "list_open_tasks/1" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      {:ok, task1} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :uncategorized_transaction,
            priority: :high,
            title: "High priority"
          },
          tenant: tenant.id
        )

      {:ok, task2} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :import_error,
            priority: :normal,
            title: "Normal priority"
          },
          tenant: tenant.id
        )

      {:ok, resolved_task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :ai_question,
            title: "Resolved task"
          },
          tenant: tenant.id
        )

      {:ok, _} = Inbox.resolve_task(resolved_task, %{}, tenant: tenant.id)

      %{tenant: tenant, task1: task1, task2: task2}
    end

    test "lists only open tasks ordered by priority", %{
      tenant: tenant,
      task1: task1,
      task2: task2
    } do
      {:ok, tasks} = Inbox.list_open_tasks(tenant: tenant.id)

      assert length(tasks) == 2
      # High priority should come first
      assert Enum.at(tasks, 0).id == task1.id
      assert Enum.at(tasks, 1).id == task2.id
    end
  end

  describe "count_open_tasks/1" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      for i <- 1..3 do
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :uncategorized_transaction,
            title: "Task #{i}"
          },
          tenant: tenant.id
        )
      end

      %{tenant: tenant}
    end

    test "counts open tasks", %{tenant: tenant} do
      assert {:ok, count} = Inbox.count_open_tasks(tenant: tenant.id)
      assert count == 3
    end
  end
end
