# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AuditImmutabilityTest do
  @moduledoc """
  Tests for audit log immutability triggers.

  These tests verify that PostgreSQL triggers correctly enforce immutability on:
  - canonical_versions: fully immutable (no UPDATE, no DELETE)
  - workflow_executions: DELETE blocked, immutable fields protected on UPDATE
  - quarantine_records: DELETE blocked, immutable fields protected on UPDATE
  """
  use Backfill.DataCase

  alias Ash.Changeset
  alias Backfill.Repo
  alias Backfill.Resources.{Finance.Invoice, Tenant}

  setup do
    tenant = create_tenant()
    Repo.put_tenant(tenant.id)

    on_exit(fn ->
      Repo.clear_tenant()
    end)

    {:ok, tenant: tenant}
  end

  describe "canonical_versions immutability" do
    test "prevents DELETE on canonical_versions", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)

      result = Repo.query("DELETE FROM canonical_versions WHERE id = $1", [version_id_bin])

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Deletion of audit log records is not permitted")
    end

    test "prevents UPDATE of immutable field: payload_hash", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)

      result =
        Repo.query(
          "UPDATE canonical_versions SET payload_hash = 'modified-hash' WHERE id = $1",
          [version_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: payload_hash")
    end

    test "prevents UPDATE of immutable field: payload", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)

      result =
        Repo.query(
          "UPDATE canonical_versions SET payload = '{\"modified\": true}' WHERE id = $1",
          [version_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: payload")
    end

    test "prevents UPDATE of immutable field: document_id", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      other_document = create_invoice(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)
      other_document_id_bin = Ecto.UUID.dump!(other_document.id)

      result =
        Repo.query(
          "UPDATE canonical_versions SET document_id = $1 WHERE id = $2",
          [other_document_id_bin, version_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: document_id")
    end

    test "prevents UPDATE of immutable field: tenant_id", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      other_tenant = create_tenant()
      Repo.put_tenant(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)
      other_tenant_id_bin = Ecto.UUID.dump!(other_tenant.id)

      result =
        Repo.query(
          "UPDATE canonical_versions SET tenant_id = $1 WHERE id = $2",
          [other_tenant_id_bin, version_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: tenant_id")
    end

    test "allows UPDATE of mutable field: latest", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)

      {:ok, result} =
        Repo.query(
          "UPDATE canonical_versions SET latest = false WHERE id = $1",
          [version_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: status", %{tenant: tenant} do
      version = create_canonical_version(tenant.id)
      version_id_bin = Ecto.UUID.dump!(version.id)

      {:ok, result} =
        Repo.query(
          "UPDATE canonical_versions SET status = 'pending' WHERE id = $1",
          [version_id_bin]
        )

      assert result.num_rows == 1
    end
  end

  describe "workflow_executions immutability" do
    test "prevents DELETE on workflow_executions", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      result =
        Repo.query("DELETE FROM workflow_executions WHERE id = $1", [execution_id_bin])

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Deletion of audit log records is not permitted")
    end

    test "prevents UPDATE of immutable field: workflow", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      result =
        Repo.query(
          "UPDATE workflow_executions SET workflow = 'modified' WHERE id = $1",
          [execution_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: workflow")
    end

    test "prevents UPDATE of immutable field: step", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      result =
        Repo.query(
          "UPDATE workflow_executions SET step = 'modified' WHERE id = $1",
          [execution_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: step")
    end

    test "prevents UPDATE of immutable field: started_at", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      # Use a clearly different timestamp (1 day ago) to ensure the trigger detects change
      result =
        Repo.query(
          "UPDATE workflow_executions SET started_at = NOW() - interval '1 day' WHERE id = $1",
          [execution_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: started_at")
    end

    test "prevents UPDATE of immutable field: tenant_id", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      other_tenant = create_tenant()
      Repo.put_tenant(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)
      other_tenant_id_bin = Ecto.UUID.dump!(other_tenant.id)

      result =
        Repo.query(
          "UPDATE workflow_executions SET tenant_id = $1 WHERE id = $2",
          [other_tenant_id_bin, execution_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: tenant_id")
    end

    test "allows UPDATE of mutable field: status", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      {:ok, result} =
        Repo.query(
          "UPDATE workflow_executions SET status = 'completed' WHERE id = $1",
          [execution_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: finished_at", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      {:ok, result} =
        Repo.query(
          "UPDATE workflow_executions SET finished_at = NOW() WHERE id = $1",
          [execution_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: error", %{tenant: tenant} do
      execution = create_workflow_execution(tenant.id)
      execution_id_bin = Ecto.UUID.dump!(execution.id)

      {:ok, result} =
        Repo.query(
          ~s|UPDATE workflow_executions SET error = '{"message": "test error"}' WHERE id = $1|,
          [execution_id_bin]
        )

      assert result.num_rows == 1
    end
  end

  describe "quarantine_records immutability" do
    test "prevents DELETE on quarantine_records", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      result = Repo.query("DELETE FROM quarantine_records WHERE id = $1", [record_id_bin])

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Deletion of audit log records is not permitted")
    end

    test "prevents UPDATE of immutable field: workflow", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      result =
        Repo.query(
          "UPDATE quarantine_records SET workflow = 'modified' WHERE id = $1",
          [record_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: workflow")
    end

    test "prevents UPDATE of immutable field: reason", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      result =
        Repo.query(
          "UPDATE quarantine_records SET reason = 'modified' WHERE id = $1",
          [record_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: reason")
    end

    test "prevents UPDATE of immutable field: payload", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      result =
        Repo.query(
          "UPDATE quarantine_records SET payload = '{\"modified\": true}' WHERE id = $1",
          [record_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: payload")
    end

    test "prevents UPDATE of immutable field: details", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      result =
        Repo.query(
          "UPDATE quarantine_records SET details = '{\"modified\": true}' WHERE id = $1",
          [record_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: details")
    end

    test "prevents UPDATE of immutable field: tenant_id", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      other_tenant = create_tenant()
      Repo.put_tenant(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)
      other_tenant_id_bin = Ecto.UUID.dump!(other_tenant.id)

      result =
        Repo.query(
          "UPDATE quarantine_records SET tenant_id = $1 WHERE id = $2",
          [other_tenant_id_bin, record_id_bin]
        )

      assert {:error, %Postgrex.Error{postgres: %{code: :raise_exception}}} = result
      assert_error_message(result, "Cannot modify immutable field: tenant_id")
    end

    test "allows UPDATE of mutable field: status", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      {:ok, result} =
        Repo.query(
          "UPDATE quarantine_records SET status = 'resolved' WHERE id = $1",
          [record_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: resolved_at", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      {:ok, result} =
        Repo.query(
          "UPDATE quarantine_records SET resolved_at = NOW() WHERE id = $1",
          [record_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: resolved_by", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      {:ok, result} =
        Repo.query(
          "UPDATE quarantine_records SET resolved_by = 'admin@test.com' WHERE id = $1",
          [record_id_bin]
        )

      assert result.num_rows == 1
    end

    test "allows UPDATE of mutable field: resolution", %{tenant: tenant} do
      record = create_quarantine_record(tenant.id)
      record_id_bin = Ecto.UUID.dump!(record.id)

      {:ok, result} =
        Repo.query(
          "UPDATE quarantine_records SET resolution = 'Fixed manually' WHERE id = $1",
          [record_id_bin]
        )

      assert result.num_rows == 1
    end
  end

  # Helper functions

  defp create_tenant do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)
    unique = System.unique_integer([:positive])

    Tenant
    |> Changeset.for_create(:create, %{
      id: tenant_id,
      name: "Test Tenant #{unique}",
      slug: "test-#{unique}"
    })
    |> Ash.create!()
  end

  defp create_canonical_version(tenant_id) do
    # First create a canonical document
    document = create_invoice(tenant_id)

    # Then create a version referencing it
    version_id = Ecto.UUID.generate()
    tenant_id_bin = Ecto.UUID.dump!(tenant_id)
    document_id_bin = Ecto.UUID.dump!(document.id)

    Repo.query!(
      """
      INSERT INTO canonical_versions (
        id, tenant_id, document_id, document_type, payload_hash, payload,
        status, currency, total_amount, document_date,
        recorded_at, inserted_at, updated_at
      ) VALUES (
        $1, $2, $3, 'invoice', 'test-hash-#{:rand.uniform(10000)}', '{"test": "data"}',
        'non_posting', 'USD', 100.00, CURRENT_DATE,
        NOW(), NOW(), NOW()
      )
      """,
      [Ecto.UUID.dump!(version_id), tenant_id_bin, document_id_bin]
    )

    %{id: version_id}
  end

  defp create_invoice(tenant_id) do
    Repo.put_tenant(tenant_id)

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Test Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant_id
      )

    Invoice
    |> Changeset.for_create(:create, %{
      tenant_id: tenant_id,
      connection_id: connection.id,
      source_system: "test",
      source_id: "inv-#{:rand.uniform(100_000)}",
      document_type: "finance.invoice",
      document_number: "INV-#{:rand.uniform(100_000)}",
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      recorded_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Ash.create!(tenant: tenant_id)
  end

  defp create_workflow_execution(tenant_id) do
    execution_id = Ecto.UUID.generate()
    tenant_id_bin = Ecto.UUID.dump!(tenant_id)

    Repo.query!(
      """
      INSERT INTO workflow_executions (
        id, workflow, step, status, started_at, tenant_id, inserted_at, updated_at
      ) VALUES (
        $1, 'test_workflow', 'test_step', 'running', NOW(), $2, NOW(), NOW()
      )
      """,
      [Ecto.UUID.dump!(execution_id), tenant_id_bin]
    )

    %{id: execution_id}
  end

  defp create_quarantine_record(tenant_id) do
    record_id = Ecto.UUID.generate()
    tenant_id_bin = Ecto.UUID.dump!(tenant_id)

    Repo.query!(
      """
      INSERT INTO quarantine_records (
        id, workflow, reason, details, payload, status, tenant_id, inserted_at, updated_at
      ) VALUES (
        $1, 'test_workflow', 'test_error', '{"error": "test"}', '{"data": "test"}',
        'open', $2, NOW(), NOW()
      )
      """,
      [Ecto.UUID.dump!(record_id), tenant_id_bin]
    )

    %{id: record_id}
  end

  defp assert_error_message({:error, %Postgrex.Error{postgres: %{message: message}}}, expected) do
    assert String.contains?(message, expected),
           "Expected error message to contain '#{expected}', got: #{message}"
  end
end
