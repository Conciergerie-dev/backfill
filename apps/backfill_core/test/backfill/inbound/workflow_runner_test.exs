# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.WorkflowRunnerTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Backfill.Inbound.WorkflowRunner
  alias Backfill.Resources.TenantConnection

  # A minimal test workflow that just passes through
  defmodule PassthroughWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.passthrough"

    @impl true
    def steps, do: [:step_one, :step_two]

    @impl true
    def handle_step(:step_one, payload, _ctx), do: {:ok, payload}

    @impl true
    def handle_step(:step_two, payload, _ctx), do: {:ok, payload}
  end

  # Workflow that returns error on step two
  defmodule ErrorWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.error"

    @impl true
    def steps, do: [:step_one, :step_two]

    @impl true
    def handle_step(:step_one, payload, _ctx), do: {:ok, payload}

    @impl true
    def handle_step(:step_two, _payload, _ctx), do: {:error, :test_error}
  end

  # Workflow that returns retry
  defmodule RetryWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.retry"

    @impl true
    def steps, do: [:step_one]

    @impl true
    def handle_step(:step_one, _payload, _ctx), do: {:retry, :rate_limited}
  end

  # Workflow that returns quarantine
  defmodule QuarantineWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.quarantine"

    @impl true
    def steps, do: [:step_one]

    @impl true
    def handle_step(:step_one, _payload, _ctx), do: {:quarantine, :invalid_data}
  end

  # Workflow that returns stop
  defmodule StopWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.stop"

    @impl true
    def steps, do: [:step_one, :step_two]

    @impl true
    def handle_step(:step_one, _payload, _ctx), do: {:stop, :already_processed}

    @impl true
    def handle_step(:step_two, payload, _ctx), do: {:ok, payload}
  end

  # Workflow that passes context between steps
  defmodule ContextWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.context"

    @impl true
    def steps, do: [:step_one, :step_two]

    @impl true
    def handle_step(:step_one, payload, ctx) do
      new_ctx = Map.put(ctx, :custom_data, "from_step_one")
      {:ok, payload, new_ctx}
    end

    @impl true
    def handle_step(:step_two, payload, ctx) do
      # Verify context was passed
      payload = Map.put(payload, :received_context, ctx[:custom_data])
      {:ok, payload}
    end
  end

  # Workflow that raises an exception
  defmodule ExceptionWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.exception"

    @impl true
    def steps, do: [:step_one]

    @impl true
    def handle_step(:step_one, _payload, _ctx) do
      raise "Test exception"
    end
  end

  # Workflow with transform step that triggers auto-enrichment
  defmodule TransformWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.transform"

    @impl true
    def steps, do: [:transform, :ingest]

    @impl true
    def handle_step(:transform, payload, _ctx) do
      canonical = %{
        "source_id" => "src_123",
        "name" => "Test"
      }

      {:ok, Map.put(payload, :canonical, canonical)}
    end

    @impl true
    def handle_step(:ingest, payload, _ctx), do: {:ok, payload}
  end

  # Workflow with step options
  defmodule StepOptionsWorkflow do
    @behaviour Backfill.Connectors.InboundWorkflow

    @impl true
    def workflow_name, do: "test.options"

    @impl true
    def steps, do: [{:step_one, [option_a: true]}, :step_two]

    @impl true
    def handle_step(:step_one, payload, ctx) do
      # Store opts in payload for assertion
      {:ok, Map.put(payload, :step_opts, ctx[:opts])}
    end

    @impl true
    def handle_step(:step_two, payload, _ctx), do: {:ok, payload}
  end

  describe "run/3 with struct payloads" do
    setup do
      tenant = tenant_fixture()
      {:ok, tenant: tenant}
    end

    test "handles payload containing TenantConnection struct without Access error", %{
      tenant: tenant
    } do
      # This payload mimics what webhook workers pass - with a TenantConnection struct
      # Previously, telemetry_step_meta used get_in(payload, [:connection, :id]) which
      # failed because TenantConnection doesn't implement Access behaviour
      connection_id = Ecto.UUID.generate()

      payload = %{
        event: %{"id" => "evt_123", "type" => "test.event"},
        connection: %TenantConnection{id: connection_id, connector: "stripe"},
        document_type: "invoice",
        event_id: "evt_123"
      }

      # Should not raise UndefinedFunctionError for TenantConnection.fetch/2
      assert {:ok, result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)
      assert result.connection.id == connection_id
    end

    test "handles payload with nil connection gracefully", %{tenant: tenant} do
      payload = %{
        event: %{"id" => "evt_456", "type" => "test.event"},
        connection: nil,
        document_type: "invoice"
      }

      assert {:ok, _result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)
    end

    test "handles payload without connection key", %{tenant: tenant} do
      payload = %{
        event: %{"id" => "evt_789", "type" => "test.event"},
        document_type: "invoice"
      }

      assert {:ok, _result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)
    end
  end

  describe "run/3 step results" do
    setup do
      tenant = tenant_fixture()
      {:ok, tenant: tenant}
    end

    test "executes all steps in order for successful workflow", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:ok, result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)
      assert result.data == "test"
    end

    test "halts workflow and returns error on step failure", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:error, :test_error} = WorkflowRunner.run(ErrorWorkflow, tenant, payload)
    end

    test "halts workflow and returns retry error", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:error, {:retry_requested, :rate_limited}} =
               WorkflowRunner.run(RetryWorkflow, tenant, payload)
    end

    test "halts workflow and returns quarantine error", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:error, {:quarantined, :invalid_data}} =
               WorkflowRunner.run(QuarantineWorkflow, tenant, payload)
    end

    test "halts workflow with stop and returns stopped result", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:ok, {:stopped, :already_processed}} =
               WorkflowRunner.run(StopWorkflow, tenant, payload)
    end

    test "handles exception in step and returns error", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:error, %RuntimeError{message: "Test exception"}} =
               WorkflowRunner.run(ExceptionWorkflow, tenant, payload)
    end
  end

  describe "run/3 context passing" do
    setup do
      tenant = tenant_fixture()
      {:ok, tenant: tenant}
    end

    test "passes context between steps when step returns {:ok, payload, ctx}", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:ok, result} = WorkflowRunner.run(ContextWorkflow, tenant, payload)
      assert result.received_context == "from_step_one"
    end

    test "initial context includes tenant and tenant_id", %{tenant: tenant} do
      # Use a workflow that exposes context
      defmodule ContextInspectWorkflow do
        @behaviour Backfill.Connectors.InboundWorkflow

        @impl true
        def workflow_name, do: "test.context_inspect"

        @impl true
        def steps, do: [:inspect]

        @impl true
        def handle_step(:inspect, payload, ctx) do
          payload =
            payload
            |> Map.put(:ctx_tenant_id, ctx[:tenant_id])
            |> Map.put(:ctx_has_tenant, not is_nil(ctx[:tenant]))

          {:ok, payload}
        end
      end

      payload = %{data: "test"}

      assert {:ok, result} = WorkflowRunner.run(ContextInspectWorkflow, tenant, payload)
      assert result.ctx_tenant_id == tenant.id
      assert result.ctx_has_tenant == true
    end
  end

  describe "run/3 step options" do
    setup do
      tenant = tenant_fixture()
      {:ok, tenant: tenant}
    end

    test "passes step options to context", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:ok, result} = WorkflowRunner.run(StepOptionsWorkflow, tenant, payload)
      assert result.step_opts == [option_a: true]
    end
  end

  describe "run/3 auto-enrichment" do
    setup do
      tenant = tenant_fixture()

      connection =
        Ash.create!(
          TenantConnection,
          %{
            connector: "test",
            connection_id: "conn_#{System.unique_integer()}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, connection: connection}
    end

    test "auto-enriches canonical with connection_id after transform step", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        data: "test",
        connection: connection
      }

      assert {:ok, result} = WorkflowRunner.run(TransformWorkflow, tenant, payload)

      # After transform, canonical should be enriched with connection_id
      assert result.canonical["connection_id"] == connection.id
      assert result.canonical["id"] == "src_123"
    end

    test "does not enrich if no connection present", %{tenant: tenant} do
      payload = %{data: "test"}

      assert {:ok, result} = WorkflowRunner.run(TransformWorkflow, tenant, payload)

      # Without connection, canonical should not have connection_id
      refute Map.has_key?(result.canonical, "connection_id")
    end
  end

  describe "quarantine behavior" do
    setup do
      tenant = tenant_fixture()
      {:ok, tenant: tenant}
    end

    test "creates quarantine record on error", %{tenant: tenant} do
      payload = %{data: "test", event_id: "evt_quarantine_test"}

      {:error, :test_error} = WorkflowRunner.run(ErrorWorkflow, tenant, payload)

      # Check quarantine was created
      quarantines = Backfill.Quarantine.list(tenant_id: tenant.id)
      assert length(quarantines) >= 1

      quarantine = Enum.find(quarantines, &(&1.workflow == "test.error"))
      assert quarantine != nil
      assert quarantine.reason == "test_error"
    end

    test "creates quarantine record on explicit quarantine return", %{tenant: tenant} do
      payload = %{data: "test"}

      {:error, {:quarantined, :invalid_data}} =
        WorkflowRunner.run(QuarantineWorkflow, tenant, payload)

      quarantines = Backfill.Quarantine.list(tenant_id: tenant.id)
      quarantine = Enum.find(quarantines, &(&1.workflow == "test.quarantine"))
      assert quarantine != nil
      assert quarantine.reason == "invalid_data"
    end

    test "does not create quarantine when quarantine is disabled", %{tenant: tenant} do
      payload = %{data: "test", event_id: "evt_quarantine_disabled"}
      initial_count = length(Backfill.Quarantine.list(tenant_id: tenant.id))

      {:error, :test_error} =
        WorkflowRunner.run(ErrorWorkflow, tenant, payload, quarantine?: false)

      final_count = length(Backfill.Quarantine.list(tenant_id: tenant.id))
      assert final_count == initial_count
    end

    test "emits one quarantine created telemetry event per runner quarantine", %{tenant: tenant} do
      handler_id = "test-workflow-quarantine-created-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach(
        handler_id,
        [:backfill, :quarantine, :created],
        fn _event, _measurements, metadata, _config ->
          if metadata.workflow == "test.error" do
            send(test_pid, {:quarantine_created, metadata})
          end
        end,
        nil
      )

      on_exit(fn ->
        :telemetry.detach(handler_id)
      end)

      payload = %{data: "test", event_id: "evt_quarantine_telemetry"}

      {:error, :test_error} = WorkflowRunner.run(ErrorWorkflow, tenant, payload)

      assert_receive {:quarantine_created, %{workflow: "test.error"}}
      refute_receive {:quarantine_created, %{workflow: "test.error"}}, 100
    end

    test "does not double-quarantine if already quarantined", %{tenant: tenant} do
      # Test workflow that returns already-quarantined error
      defmodule AlreadyQuarantinedWorkflow do
        @behaviour Backfill.Connectors.InboundWorkflow

        @impl true
        def workflow_name, do: "test.already_quarantined"

        @impl true
        def steps, do: [:step_one]

        @impl true
        def handle_step(:step_one, _payload, _ctx) do
          # Return error structure that indicates already quarantined
          {:error, {:ingestion_failed, {:validation_error, %{quarantine_id: "existing_id"}}}}
        end
      end

      initial_count = length(Backfill.Quarantine.list(tenant_id: tenant.id))

      payload = %{data: "test"}
      {:error, _} = WorkflowRunner.run(AlreadyQuarantinedWorkflow, tenant, payload)

      # Should not create new quarantine
      final_count = length(Backfill.Quarantine.list(tenant_id: tenant.id))
      assert final_count == initial_count
    end
  end

  describe "telemetry" do
    setup do
      tenant = tenant_fixture()

      # Attach telemetry handler
      test_pid = self()

      :telemetry.attach_many(
        "test-workflow-telemetry",
        [
          [:backfill, :workflow, :step]
        ],
        fn event, measurements, metadata, _config ->
          send(test_pid, {:telemetry, event, measurements, metadata})
        end,
        nil
      )

      on_exit(fn ->
        :telemetry.detach("test-workflow-telemetry")
      end)

      {:ok, tenant: tenant}
    end

    test "emits telemetry events for each step", %{tenant: tenant} do
      payload = %{data: "test"}

      {:ok, _result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)

      # Should receive telemetry for both steps
      assert_receive {:telemetry, [:backfill, :workflow, :step], %{duration: _}, metadata1}
      assert metadata1.step == :step_one or metadata1.step == :step_two

      assert_receive {:telemetry, [:backfill, :workflow, :step], %{duration: _}, metadata2}
      assert metadata2.step == :step_one or metadata2.step == :step_two
    end

    test "includes workflow name in telemetry", %{tenant: tenant} do
      payload = %{data: "test"}

      {:ok, _result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)

      assert_receive {:telemetry, [:backfill, :workflow, :step], _, metadata}
      assert metadata.workflow == "test.passthrough"
    end

    test "includes tenant_id in telemetry", %{tenant: tenant} do
      payload = %{data: "test"}

      {:ok, _result} = WorkflowRunner.run(PassthroughWorkflow, tenant, payload)

      assert_receive {:telemetry, [:backfill, :workflow, :step], _, metadata}
      assert metadata.tenant_id == tenant.id
    end
  end
end
