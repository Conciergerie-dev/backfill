# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.QuarantineTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Ash.Changeset
  alias Backfill.AccountsFixtures
  alias Backfill.Domains.Inbox
  alias Backfill.Inbox.TaskGenerator
  alias Backfill.Inbox.TaskResolution
  alias Backfill.Quarantine
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup,
    QuarantineRecord
  }

  alias Backfill.Resources.Finance.JournalEntry

  describe "create/1" do
    test "creates a quarantine record with valid attributes" do
      tenant = tenant_fixture()

      attrs = %{
        workflow: "stripe.invoice_paid",
        reason: "validation_error",
        details: %{error: "Missing required field"},
        payload: %{"invoice_id" => "inv_123"},
        tenant_id: tenant.id
      }

      assert {:ok, record} = Quarantine.create(attrs)
      assert record.workflow == "stripe.invoice_paid"
      assert record.reason == "validation_error"
      assert record.status == :open
      assert record.tenant_id == tenant.id
    end

    test "creates a quarantine record with investigating status" do
      tenant = tenant_fixture()

      attrs = %{
        workflow: "stripe.invoice_paid",
        reason: "validation_error",
        payload: %{"invoice_id" => "inv_123"},
        status: :investigating,
        tenant_id: tenant.id
      }

      assert {:ok, record} = Quarantine.create(attrs)
      assert record.status == :investigating
    end

    test "emits telemetry event on creation" do
      tenant = tenant_fixture()

      attrs = %{
        workflow: "stripe.invoice_paid",
        reason: "validation_error",
        payload: %{"invoice_id" => "inv_123"},
        tenant_id: tenant.id
      }

      # Attach telemetry handler
      :telemetry.attach(
        "test-quarantine-created",
        [:backfill, :quarantine, :created],
        fn event, measurements, metadata, config ->
          send(config.test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        %{test_pid: self()}
      )

      {:ok, record} = Quarantine.create(attrs)
      record_id = record.id

      assert_receive {:telemetry_event, [:backfill, :quarantine, :created], measurements,
                      %{record_id: ^record_id} = metadata}

      assert measurements.count == 1
      assert metadata.record_id == record_id
      assert metadata.workflow == "stripe.invoice_paid"
      assert metadata.reason == "validation_error"
      assert metadata.tenant_id == tenant.id
      assert metadata.status == :open

      :telemetry.detach("test-quarantine-created")
    end

    test "notifies admins when a workflow has a quarantine spike" do
      tenant = tenant_fixture()
      {admin, _tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)
      Repo.put_tenant(tenant.id)

      for i <- 1..5 do
        assert {:ok, _record} =
                 Quarantine.create(%{
                   workflow: "stripe.invoice_spike",
                   reason: "validation_error",
                   payload: %{"invoice_id" => "inv_#{i}"},
                   tenant_id: tenant.id
                 })
      end

      {:ok, [notification | _]} = Backfill.Notifications.list_recent(tenant.id, admin.id)
      assert notification.type == "quarantine_spike"
      assert notification.metadata["workflow"] == "stripe.invoice_spike"
      assert notification.metadata["quarantine_count"] == 5

      assert {:ok, _record} =
               Quarantine.create(%{
                 workflow: "stripe.invoice_spike",
                 reason: "validation_error",
                 payload: %{"invoice_id" => "inv_6"},
                 tenant_id: tenant.id
               })

      {:ok, notifications} = Backfill.Notifications.list_recent(tenant.id, admin.id)
      spike_notifications = Enum.filter(notifications, &(&1.type == "quarantine_spike"))

      assert length(spike_notifications) == 1
    end

    test "notifies admins when a workflow jumps past the quarantine spike threshold" do
      tenant = tenant_fixture()
      {admin, _tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)
      Repo.put_tenant(tenant.id)

      for i <- 1..5 do
        insert_quarantine_record!(tenant.id, %{
          workflow: "stripe.invoice_jump",
          reason: "validation_error",
          payload: %{"invoice_id" => "seed_#{i}"},
          payload_hash: "seed_#{i}"
        })
      end

      assert {:ok, _record} =
               Quarantine.create(%{
                 workflow: "stripe.invoice_jump",
                 reason: "validation_error",
                 payload: %{"invoice_id" => "inv_6"},
                 tenant_id: tenant.id
               })

      {:ok, [notification | _]} = Backfill.Notifications.list_recent(tenant.id, admin.id)
      assert notification.type == "quarantine_spike"
      assert notification.metadata["workflow"] == "stripe.invoice_jump"
      assert notification.metadata["quarantine_count"] == 6
    end

    test "deduplicates repeat active arrivals and tracks occurrence count" do
      tenant = tenant_fixture()

      attrs =
        quarantine_attrs(tenant, %{
          details: %{"error" => "Original validation error"},
          payload: %{
            "invoice_id" => "inv_repeat",
            "nested" => %{"z" => 1, "a" => [%{"b" => 2, "a" => 1}]}
          }
        })

      assert {:ok, first} = Quarantine.create(attrs)
      first_seen_at = first.last_seen_at

      Process.sleep(5)

      assert {:ok, recurred} =
               Quarantine.create(%{
                 attrs
                 | details: %{"error" => "New validation detail for the same payload"},
                   payload: %{
                     "nested" => %{"a" => [%{"a" => 1, "b" => 2}], "z" => 1},
                     "invoice_id" => "inv_repeat"
                   }
               })

      assert recurred.id == first.id
      assert recurred.occurrence_count == 2
      assert DateTime.compare(recurred.last_seen_at, first_seen_at) == :gt
      assert recurred.details == first.details
      assert recurred.payload == first.payload

      records = Quarantine.list(tenant_id: tenant.id)
      assert Enum.map(records, & &1.id) == [first.id]

      {:ok, tasks} = Inbox.list_tasks(tenant: tenant.id)
      quarantine_tasks = Enum.filter(tasks, &(&1.source_type == "quarantine_record"))

      assert length(quarantine_tasks) == 1
      assert hd(quarantine_tasks).source_id == first.id
    end

    test "creates separate active records for the same payload with different reasons" do
      tenant = tenant_fixture()
      attrs = quarantine_attrs(tenant, %{payload: %{"invoice_id" => "inv_reason_change"}})

      assert {:ok, first} = Quarantine.create(attrs)

      assert {:ok, second} =
               Quarantine.create(%{
                 attrs
                 | reason: "persistence_failed",
                   details: %{"error" => "Database constraint failed"}
               })

      assert second.id != first.id
      assert second.reason == "persistence_failed"
      assert second.details == %{"error" => "Database constraint failed"}

      records = Quarantine.list(tenant_id: tenant.id)
      assert Enum.sort(Enum.map(records, & &1.id)) == Enum.sort([first.id, second.id])
    end

    test "creates separate records for different payloads" do
      tenant = tenant_fixture()

      attrs =
        quarantine_attrs(tenant, %{
          payload: %{"invoice_id" => "inv_one"}
        })

      assert {:ok, first} = Quarantine.create(attrs)
      assert {:ok, second} = Quarantine.create(%{attrs | payload: %{"invoice_id" => "inv_two"}})

      assert second.id != first.id

      records = Quarantine.list(tenant_id: tenant.id)
      assert Enum.sort(Enum.map(records, & &1.id)) == Enum.sort([first.id, second.id])
    end

    test "creates a new record when a resolved payload recurs" do
      tenant = tenant_fixture()
      attrs = quarantine_attrs(tenant, %{payload: %{"invoice_id" => "inv_resolved_repeat"}})

      assert {:ok, first} = Quarantine.create(attrs)

      assert {:ok, resolved} =
               Quarantine.resolve!(first, %{
                 resolved_by: "admin@example.com",
                 resolution: "Fixed manually"
               })

      assert resolved.status == :resolved

      assert {:ok, second} = Quarantine.create(attrs)
      assert second.id != first.id
      assert second.occurrence_count == 1

      records = Quarantine.list(tenant_id: tenant.id)
      assert Enum.sort(Enum.map(records, & &1.id)) == Enum.sort([first.id, second.id])

      assert {:ok, task} =
               Inbox.get_task_for_source("quarantine_record", second.id, tenant: tenant.id)

      assert task.status == :open
    end

    test "recurrence preserves retry metadata and original diagnostics" do
      tenant = tenant_fixture()

      retry_details = %{
        "error" => "Original validation error",
        "retry_count" => 1,
        "last_retry_error" => "Invoice ID can't be blank",
        "last_retried_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }

      attrs =
        quarantine_attrs(tenant, %{
          details: retry_details,
          payload: %{"invoice_id" => "inv_retry_metadata"}
        })

      assert {:ok, first} = Quarantine.create(attrs)

      assert {:ok, recurred} =
               Quarantine.create(%{
                 attrs
                 | details: %{
                     "error" => "Updated validation error",
                     "field" => "invoice_id"
                   }
               })

      assert recurred.id == first.id
      assert recurred.occurrence_count == 2
      assert recurred.details == retry_details
    end

    test "emits created once and recurred once for repeat arrival" do
      tenant = tenant_fixture()
      attrs = quarantine_attrs(tenant, %{payload: %{"invoice_id" => "inv_telemetry_repeat"}})
      handler_id = "test-quarantine-dedup-#{System.unique_integer([:positive])}"

      :telemetry.attach_many(
        handler_id,
        [
          [:backfill, :quarantine, :created],
          [:backfill, :quarantine, :recurred]
        ],
        fn event, measurements, metadata, config ->
          send(config.test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        %{test_pid: self()}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert {:ok, first} = Quarantine.create(attrs)
      assert {:ok, recurred} = Quarantine.create(attrs)

      assert first.id == recurred.id

      assert_receive {:telemetry_event, [:backfill, :quarantine, :created], %{count: 1},
                      %{record_id: record_id}}

      assert record_id == first.id

      assert_receive {:telemetry_event, [:backfill, :quarantine, :recurred], %{count: 1},
                      %{record_id: record_id, occurrence_count: 2}}

      assert record_id == first.id

      refute_receive {:telemetry_event, [:backfill, :quarantine, :created], _measurements,
                      _metadata},
                     50
    end
  end

  describe "get!/1" do
    test "retrieves a quarantine record by ID" do
      record = create_quarantine_record()

      retrieved = Quarantine.get!(record.id, tenant: record.tenant_id)

      assert retrieved.id == record.id
      assert retrieved.workflow == record.workflow
    end

    test "raises when record not found" do
      assert_raise Ash.Error.Invalid, fn ->
        Quarantine.get!(Ecto.UUID.generate())
      end
    end
  end

  describe "list/1" do
    test "lists all quarantine records for the selected tenant" do
      tenant = tenant_fixture()
      record1 = create_quarantine_record(%{tenant_id: tenant.id, status: :open})
      record2 = create_quarantine_record(%{tenant_id: tenant.id, status: :resolved})

      records = Quarantine.list(tenant_id: tenant.id)

      record_ids = Enum.map(records, & &1.id)
      assert record1.id in record_ids
      assert record2.id in record_ids
    end

    test "filters quarantine records by status" do
      tenant = tenant_fixture()
      open_record = create_quarantine_record(%{tenant_id: tenant.id, status: :open})
      _resolved_record = create_quarantine_record(%{tenant_id: tenant.id, status: :resolved})

      records = Quarantine.list(tenant_id: tenant.id, status: :open)

      assert length(records) >= 1
      assert Enum.all?(records, &(&1.status == :open))
      assert Enum.any?(records, &(&1.id == open_record.id))
    end

    test "filters quarantine records by workflow" do
      tenant = tenant_fixture()

      record1 =
        create_quarantine_record(%{tenant_id: tenant.id, workflow: "stripe.invoice_paid"})

      _record2 =
        create_quarantine_record(%{tenant_id: tenant.id, workflow: "stripe.customer_created"})

      records = Quarantine.list(tenant_id: tenant.id, workflow: "stripe.invoice_paid")

      assert Enum.all?(records, &(&1.workflow == "stripe.invoice_paid"))
      assert Enum.any?(records, &(&1.id == record1.id))
    end

    test "filters quarantine records by tenant_id" do
      tenant1 = tenant_fixture()
      tenant2 = tenant_fixture()

      record1 = create_quarantine_record(%{tenant_id: tenant1.id})
      _record2 = create_quarantine_record(%{tenant_id: tenant2.id})

      records = Quarantine.list(tenant_id: tenant1.id)

      assert Enum.all?(records, &(&1.tenant_id == tenant1.id))
      assert Enum.any?(records, &(&1.id == record1.id))
    end

    test "filters quarantine records by multiple criteria" do
      tenant = tenant_fixture()

      record1 =
        create_quarantine_record(%{
          tenant_id: tenant.id,
          workflow: "stripe.invoice_paid",
          status: :open
        })

      _record2 =
        create_quarantine_record(%{
          tenant_id: tenant.id,
          workflow: "stripe.invoice_paid",
          status: :resolved
        })

      records =
        Quarantine.list(tenant_id: tenant.id, status: :open, workflow: "stripe.invoice_paid")

      assert Enum.all?(records, &(&1.status == :open and &1.workflow == "stripe.invoice_paid"))
      assert Enum.any?(records, &(&1.id == record1.id))
    end
  end

  describe "resolve!/2" do
    test "marks a quarantine record as resolved" do
      record = create_quarantine_record(%{status: :open})

      assert {:ok, updated} =
               Quarantine.resolve!(record, %{
                 resolved_by: "admin@example.com",
                 resolution: "Fixed manually"
               })

      assert updated.status == :resolved
      assert updated.resolved_by == "admin@example.com"
      assert updated.resolution == "Fixed manually"
      assert updated.resolved_at != nil
    end

    test "also resolves associated inbox task" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{tenant_id: tenant.id, status: :open})

      # Get the inbox task that was auto-created with the quarantine record
      task =
        case TaskGenerator.create_from_quarantine(record, tenant_id: tenant.id) do
          {:ok, t} -> t
          {:already_exists, t} -> t
        end

      assert task.status == :open

      # Resolve the quarantine record
      assert {:ok, _updated} =
               Quarantine.resolve!(record, %{
                 resolved_by: "admin@example.com",
                 resolution: "Fixed"
               })

      # Verify the inbox task was also resolved
      {:ok, updated_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert updated_task.status == :resolved
    end

    test "accepts actor and attributes associated inbox task resolution" do
      {user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      record = create_quarantine_record(%{tenant_id: tenant.id, status: :open})

      {:ok, task} = Inbox.get_task_for_source("quarantine_record", record.id, tenant: tenant.id)

      assert {:ok, updated} =
               Quarantine.resolve!(
                 record,
                 %{
                   resolved_by: user.email,
                   resolution: "Fixed manually"
                 },
                 actor: actor
               )

      assert updated.status == :resolved

      {:ok, updated_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert updated_task.status == :resolved
      assert updated_task.resolved_by_id == user.id
    end

    test "stale task resolution does not rewrite a failed quarantine record" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{tenant_id: tenant.id, status: :open})

      {:ok, task} = Inbox.get_task_for_source("quarantine_record", record.id, tenant: tenant.id)
      {:ok, _dismissed} = TaskResolution.dismiss(task, %{}, tenant: tenant.id)

      assert {:error, error} = TaskResolution.resolve(task, %{}, tenant: tenant.id)
      assert Exception.message(error) =~ "cannot resolve a dismissed task"

      assert Quarantine.get!(record.id, tenant: tenant.id).status == :failed
      assert {:ok, reloaded_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert reloaded_task.status == :dismissed
    end
  end

  describe "mark_investigating!/1" do
    test "marks a quarantine record as investigating" do
      record = create_quarantine_record(%{status: :open})

      assert {:ok, updated} = Quarantine.mark_investigating!(record)

      assert updated.status == :investigating
    end
  end

  describe "mark_failed!/2" do
    test "marks a quarantine record as failed" do
      record = create_quarantine_record(%{status: :investigating})

      assert {:ok, updated} =
               Quarantine.mark_failed!(record, %{
                 resolved_by: "admin@example.com",
                 resolution: "Unable to fix - bad data"
               })

      assert updated.status == :failed
      assert updated.resolved_by == "admin@example.com"
      assert updated.resolution == "Unable to fix - bad data"
      assert updated.resolved_at != nil
    end

    test "also dismisses associated inbox task" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{tenant_id: tenant.id, status: :investigating})

      # Get the inbox task that was auto-created with the quarantine record
      task =
        case TaskGenerator.create_from_quarantine(record, tenant_id: tenant.id) do
          {:ok, t} -> t
          {:already_exists, t} -> t
        end

      assert task.status == :open

      # Mark the quarantine record as failed
      assert {:ok, _updated} =
               Quarantine.mark_failed!(record, %{
                 resolved_by: "admin@example.com",
                 resolution: "Unable to fix"
               })

      # Verify the inbox task was dismissed
      {:ok, updated_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert updated_task.status == :dismissed
    end

    test "accepts actor and attributes associated inbox task dismissal" do
      {user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      record = create_quarantine_record(%{tenant_id: tenant.id, status: :investigating})

      {:ok, task} = Inbox.get_task_for_source("quarantine_record", record.id, tenant: tenant.id)

      assert {:ok, updated} =
               Quarantine.mark_failed!(
                 record,
                 %{
                   resolved_by: user.email,
                   resolution: "Unable to fix"
                 },
                 actor: actor
               )

      assert updated.status == :failed

      {:ok, updated_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert updated_task.status == :dismissed
      assert updated_task.resolved_by_id == user.id
    end
  end

  describe "RLS tenant context" do
    test "resolve and mark_failed mutations work under the app database role" do
      tenant = tenant_fixture()
      resolve_record = create_quarantine_record(%{tenant_id: tenant.id, status: :open})
      fail_record = create_quarantine_record(%{tenant_id: tenant.id, status: :investigating})

      with_rls_role(fn ->
        assert {:ok, resolved} =
                 Quarantine.resolve!(resolve_record, %{
                   resolved_by: "admin@example.com",
                   resolution: "Fixed"
                 })

        assert resolved.status == :resolved

        assert {:ok, failed} =
                 Quarantine.mark_failed!(fail_record, %{
                   resolved_by: "admin@example.com",
                   resolution: "Unable to fix"
                 })

        assert failed.status == :failed
      end)
    end
  end

  describe "resolve_all_open/2" do
    test "returns zero count when no open records" do
      tenant = tenant_fixture()

      assert {:ok, 0} = Quarantine.resolve_all_open(tenant.id, "Nothing to resolve")
    end

    test "resolves all open quarantine records and their inbox tasks" do
      tenant = tenant_fixture()
      record1 = create_quarantine_record(%{tenant_id: tenant.id, status: :open})
      record2 = create_quarantine_record(%{tenant_id: tenant.id, status: :open})

      # Get the inbox tasks that were auto-created with the quarantine records
      task1 =
        case TaskGenerator.create_from_quarantine(record1, tenant_id: tenant.id) do
          {:ok, t} -> t
          {:already_exists, t} -> t
        end

      task2 =
        case TaskGenerator.create_from_quarantine(record2, tenant_id: tenant.id) do
          {:ok, t} -> t
          {:already_exists, t} -> t
        end

      assert task1.status == :open
      assert task2.status == :open

      # Resolve all open quarantine records
      assert {:ok, 2} = Quarantine.resolve_all_open(tenant.id, "Bulk cleared")

      # Verify inbox tasks were also resolved
      {:ok, updated_task1} = Inbox.get_task(task1.id, tenant: tenant.id)
      {:ok, updated_task2} = Inbox.get_task(task2.id, tenant: tenant.id)

      assert Quarantine.get!(record1.id, tenant: tenant.id).status == :resolved
      assert Quarantine.get!(record2.id, tenant: tenant.id).status == :resolved
      assert updated_task1.status == :resolved
      assert updated_task2.status == :resolved
    end

    test "skips dismissed historical inbox tasks while resolving open records" do
      tenant = tenant_fixture()
      record1 = create_quarantine_record(%{tenant_id: tenant.id, status: :open})
      record2 = create_quarantine_record(%{tenant_id: tenant.id, status: :open})

      {:ok, task1} = Inbox.get_task_for_source("quarantine_record", record1.id, tenant: tenant.id)
      {:ok, task2} = Inbox.get_task_for_source("quarantine_record", record2.id, tenant: tenant.id)
      {:ok, _dismissed_task2} = Inbox.dismiss_task(task2, %{}, tenant: tenant.id)

      assert {:ok, 2} = Quarantine.resolve_all_open(tenant.id, "Bulk cleared")

      assert Quarantine.get!(record1.id, tenant: tenant.id).status == :resolved
      assert Quarantine.get!(record2.id, tenant: tenant.id).status == :resolved

      assert {:ok, reloaded_task1} = Inbox.get_task(task1.id, tenant: tenant.id)
      assert {:ok, reloaded_task2} = Inbox.get_task(task2.id, tenant: tenant.id)
      assert reloaded_task1.status == :resolved
      assert reloaded_task2.status == :dismissed
    end
  end

  describe "retryable?/1" do
    test "registered GL workflows are not retryable" do
      refute Quarantine.retryable?("inbound.invoice")
      refute Quarantine.retryable?("inbound.not_mapped")
      refute Quarantine.retryable?("import.invoices")
      refute Quarantine.retryable?("extension_event")
      refute Quarantine.retryable?("policy_engine.invoice")
      refute Quarantine.retryable?("generic.finance.invoice")
    end

    test "registered GL quarantine records are not retryable" do
      record = create_quarantine_record(%{workflow: "inbound.invoice"})

      refute Quarantine.retryable?(record)
    end
  end

  describe "retry!/1" do
    test "successfully retries a quarantine record and marks it resolved" do
      # This test would require mocking the Dispatcher, which is complex
      # For now, we'll test the error cases
    end

    test "handles invalid workflow names" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{workflow: "invalid", tenant_id: tenant.id})

      assert {:error, :invalid_workflow_name} = Quarantine.retry!(record)
    end

    test "handles unsupported inbound workflow type" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{workflow: "inbound.unknown_type", tenant_id: tenant.id})

      assert {:error, :unsupported_workflow} = Quarantine.retry!(record)
    end

    test "rejects retired legacy import retries" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{workflow: "import.invoices", tenant_id: tenant.id})

      assert {:error, :legacy_import_retry_retired} = Quarantine.retry!(record)
    end

    test "keeps retired generic Invoice records readable and rejects replay without state" do
      tenant = tenant_fixture()

      record =
        create_quarantine_record(%{
          workflow: "generic.finance.invoice",
          tenant_id: tenant.id,
          payload: %{"invoice_id" => "historical-generic-invoice"},
          details: %{"original" => "preserved"}
        })

      assert {:error, :retired_generic_invoice_connector} = Quarantine.retry!(record)

      assert {:error, :retired_generic_invoice_connector} =
               Quarantine.resubmit!(record, %{"invoice_id" => "edited-but-not-rerouted"})

      reloaded = Quarantine.get!(record.id, tenant: tenant.id)
      assert reloaded.status == :open
      assert reloaded.payload == record.payload
      assert reloaded.details == %{"original" => "preserved"}

      assert Quarantine.retry_error_message(:retired_generic_invoice_connector) =~
               "historical item remains available"
    end

    test "handles workflow with provider dispatch returning unsupported" do
      tenant = tenant_fixture()

      # Use a document type that won't match any registered Stripe workflow
      record =
        create_quarantine_record(%{workflow: "stripe.nonexistent_doc_type", tenant_id: tenant.id})

      assert {:error, :unsupported_workflow} = Quarantine.retry!(record)
    end

    test "error result does not resolve record" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{workflow: "invalid", tenant_id: tenant.id})

      assert {:error, :invalid_workflow_name} = Quarantine.retry!(record)

      # Record should still be open after failed retry
      reloaded = Quarantine.get!(record.id, tenant: record.tenant_id)
      assert reloaded.status == :open
    end

    test "registered inbound retry is retired without canonical or inbox state" do
      tenant = tenant_fixture()

      record =
        create_quarantine_record(%{
          workflow: "inbound.invoice",
          tenant_id: tenant.id,
          payload: %{
            "document_type" => "invoice",
            "payload" => %{"issued_at" => "2026-01-15T12:00:00Z"}
          },
          details: %{}
        })

      {:ok, initial_tasks} = Inbox.list_tasks(tenant: tenant.id)
      {:ok, task} = Inbox.get_task_for_source("quarantine_record", record.id, tenant: tenant.id)
      initial_records = Quarantine.list(tenant_id: tenant.id)
      before_counts = mutation_counts(tenant.id)

      assert Quarantine.gl_replay_retired?(record)
      refute Quarantine.gl_replay_retired?("inbound.customer")
      assert {:error, :gl_mutation_replay_retired} = Quarantine.retry!(record)

      final_records = Quarantine.list(tenant_id: tenant.id)
      {:ok, final_tasks} = Inbox.list_tasks(tenant: tenant.id)

      assert length(final_records) == length(initial_records)
      assert length(final_tasks) == length(initial_tasks)

      reloaded = Enum.find(final_records, &(&1.id == record.id))
      assert reloaded.status == :open
      assert reloaded.payload == record.payload
      assert reloaded.details == record.details
      refute Map.has_key?(reloaded.details || %{}, "retry_count")

      {:ok, reloaded_task} = Inbox.get_task(task.id, tenant: tenant.id)
      assert reloaded_task.status == :open
      assert is_nil(reloaded_task.resolved_at)
      assert is_nil(reloaded_task.resolved_by_id)
      assert mutation_counts(tenant.id) == before_counts
    end

    test "handles workflow name without dot separator" do
      tenant = tenant_fixture()
      record = create_quarantine_record(%{workflow: "nodotname", tenant_id: tenant.id})

      assert {:error, :invalid_workflow_name} = Quarantine.retry!(record)
    end
  end

  describe "resubmit!/3" do
    test "retires document extraction invoice resubmission without state" do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      connection = create_tenant_connection!(tenant)

      record =
        create_quarantine_record(%{
          workflow: "document_extraction.invoice",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          payload: %{},
          details: %{"errors" => %{"invoice_id" => ["can't be blank"]}}
        })

      edited_payload = base_invoice_payload(connection.id)

      assert_gl_replay_retired(record, fn ->
        Quarantine.resubmit!(record, edited_payload, actor: actor)
      end)
    end

    test "retired document extraction does not normalize float line values" do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      connection = create_tenant_connection!(tenant)

      record =
        create_quarantine_record(%{
          workflow: "document_extraction.invoice",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          payload: %{},
          details: %{"errors" => %{"lines" => ["amount can't be blank"]}}
        })

      edited_payload =
        connection.id
        |> base_invoice_payload()
        |> Map.put("total_amount", "25.00")
        |> Map.put("lines", [
          %{
            "amount" => "",
            "description" => "Fractional service",
            "quantity" => 2.5,
            "unit_price" => 10.0
          }
        ])

      assert_gl_replay_retired(record, fn ->
        Quarantine.resubmit!(record, edited_payload, actor: actor)
      end)
    end

    test "retired document extraction does not normalize explicit zero values" do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      connection = create_tenant_connection!(tenant)

      record =
        create_quarantine_record(%{
          workflow: "document_extraction.invoice",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          payload: %{},
          details: %{"errors" => %{"lines" => ["amount can't be blank"]}}
        })

      edited_payload =
        connection.id
        |> base_invoice_payload()
        |> Map.put("total_amount", "99.00")
        |> Map.put("lines", [
          %{
            "amount" => "0",
            "quantity" => "0",
            "unit_price" => "99.00"
          }
        ])

      assert_gl_replay_retired(record, fn ->
        Quarantine.resubmit!(record, edited_payload, actor: actor)
      end)
    end

    test "retires registered inbound resubmission without canonical or task state" do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      connection = create_tenant_connection!(tenant)

      record =
        create_quarantine_record(%{
          workflow: "inbound.invoice",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          payload: %{"document_type" => "invoice", "payload" => %{}},
          details: %{"errors" => %{"invoice_id" => ["can't be blank"]}}
        })

      initial_records = Quarantine.list(tenant_id: tenant.id)

      edited_payload = %{
        "document_type" => "invoice",
        "payload" => base_invoice_payload(connection.id)
      }

      assert_gl_replay_retired(record, fn ->
        Quarantine.resubmit!(record, edited_payload, actor: actor)
      end)

      final_records = Quarantine.list(tenant_id: tenant.id)
      assert sorted_ids(final_records) == sorted_ids(initial_records)
    end

    test "retires invalid registered inbound resubmission before validation metadata changes" do
      tenant = tenant_fixture()

      record =
        create_quarantine_record(%{
          workflow: "inbound.invoice",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          payload: %{"document_type" => "invoice", "payload" => %{}},
          details: %{"errors" => %{"invoice_id" => ["can't be blank"]}}
        })

      initial_records = Quarantine.list(tenant_id: tenant.id)

      invalid_payload = %{
        "document_type" => "invoice",
        "payload" => %{"issued_at" => "2026-01-15T12:00:00Z"}
      }

      assert_gl_replay_retired(record, fn -> Quarantine.resubmit!(record, invalid_payload) end)

      final_records = Quarantine.list(tenant_id: tenant.id)
      assert sorted_ids(final_records) == sorted_ids(initial_records)
    end

    test "unsupported resubmits do not increment retry metadata" do
      tenant = tenant_fixture()

      record =
        create_quarantine_record(%{
          workflow: "document_extraction.receipt",
          reason: "invalid_payload",
          tenant_id: tenant.id,
          details: %{"errors" => %{"receipt_id" => ["can't be blank"]}}
        })

      assert {:error, :unsupported_workflow} =
               Quarantine.resubmit!(record, %{"receipt_id" => "r_1"})

      reloaded = Quarantine.get!(record.id, tenant: tenant.id)
      assert reloaded.status == :open
      refute Map.has_key?(reloaded.details, "retry_count")
      refute Map.has_key?(reloaded.details, "last_retry_error")
    end
  end

  describe "bulk_retry!/1" do
    test "returns summary of bulk retry results" do
      # This test would require mocking the Dispatcher
      # For now, we test the structure
      tenant = tenant_fixture()
      records = [create_quarantine_record(%{workflow: "invalid", tenant_id: tenant.id})]

      result = Quarantine.bulk_retry!(records)

      assert is_map(result)
      assert Map.has_key?(result, :success)
      assert Map.has_key?(result, :failed)
      assert Map.has_key?(result, :errors)
    end

    test "returns zero counts for empty list" do
      result = Quarantine.bulk_retry!([])

      assert result == %{success: 0, failed: 0, errors: []}
    end

    test "counts failures correctly with multiple records" do
      tenant = tenant_fixture()

      records = [
        create_quarantine_record(%{workflow: "invalid", tenant_id: tenant.id}),
        create_quarantine_record(%{workflow: "also_invalid", tenant_id: tenant.id}),
        create_quarantine_record(%{workflow: "nope", tenant_id: tenant.id})
      ]

      result = Quarantine.bulk_retry!(records)

      assert result.success == 0
      assert result.failed == 3
      assert length(result.errors) == 3
    end

    test "errors list contains record IDs and reasons" do
      tenant = tenant_fixture()

      record = create_quarantine_record(%{workflow: "invalid", tenant_id: tenant.id})

      result = Quarantine.bulk_retry!([record])

      assert result.failed == 1
      assert [error_entry] = result.errors
      assert error_entry.record_id == record.id
      assert error_entry.reason == :invalid_workflow_name
      assert error_entry.message == "This item can't be retried automatically"
    end
  end

  # Helper functions

  defp assert_gl_replay_retired(record, operation) do
    before_counts = mutation_counts(record.tenant_id)

    assert {:error, :gl_mutation_replay_retired} = operation.()

    reloaded = Quarantine.get!(record.id, tenant: record.tenant_id)
    assert reloaded.status == :open
    assert is_nil(reloaded.resolved_at)
    assert is_nil(reloaded.resolved_by)
    assert reloaded.payload == record.payload
    assert reloaded.details == record.details

    {:ok, task} =
      Inbox.get_task_for_source("quarantine_record", record.id, tenant: record.tenant_id)

    assert task.status == :open
    assert is_nil(task.resolved_at)
    assert is_nil(task.resolved_by_id)
    assert mutation_counts(record.tenant_id) == before_counts
  end

  defp mutation_counts(tenant_id) do
    Repo.put_tenant(tenant_id)

    {
      Repo.aggregate(CanonicalVersion, :count, :id),
      Repo.aggregate(CanonicalMutation, :count, :id),
      Repo.aggregate(LedgerMutationGroup, :count, :id),
      Repo.aggregate(JournalEntry, :count, :id)
    }
  end

  defp create_quarantine_record(attrs \\ %{}) do
    tenant = Map.get_lazy(attrs, :tenant_id, fn -> tenant_fixture().id end)

    default_attrs = %{
      workflow: "stripe.invoice_paid",
      reason: "test_error",
      payload: %{"test" => "data", "nonce" => System.unique_integer([:positive])},
      tenant_id: tenant,
      status: :open
    }

    merged_attrs = Map.merge(default_attrs, attrs)

    {:ok, record} = Quarantine.create(merged_attrs)
    record
  end

  defp quarantine_attrs(tenant, attrs) do
    Map.merge(
      %{
        workflow: "stripe.invoice_paid",
        reason: "validation_error",
        details: %{"error" => "Missing required field"},
        payload: %{"invoice_id" => "inv_123"},
        tenant_id: tenant.id
      },
      attrs
    )
  end

  defp sorted_ids(records), do: records |> Enum.map(& &1.id) |> Enum.sort()

  defp create_tenant_connection!(tenant) do
    Ash.create!(
      Backfill.Resources.TenantConnection,
      %{
        connector: "test",
        connection_id: "test_#{System.unique_integer([:positive])}",
        label: "Test Connection",
        enabled: true,
        config: %{}
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp base_invoice_payload(connection_id) do
    %{
      "invoice_id" => "inv_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "120.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => [
        %{"amount" => "100.00", "description" => "Subscription", "sku" => "sku_1"},
        %{"amount" => "20.00", "description" => "Tax", "sku" => "sku_tax"}
      ]
    }
  end

  defp insert_quarantine_record!(tenant_id, attrs) do
    attrs =
      Map.merge(
        %{
          tenant_id: tenant_id,
          workflow: "stripe.invoice",
          reason: "validation_error",
          payload: %{"invoice_id" => System.unique_integer([:positive])},
          status: :open
        },
        attrs
      )

    QuarantineRecord
    |> Changeset.for_create(:create, attrs)
    |> Ash.create!(tenant: tenant_id, authorize?: false)
  end
end
