# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.RefundReceiptWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  alias Ash
  alias Backfill.Inbound.Finance.RefundReceiptWorkflow
  alias Backfill.Resources.{CanonicalVersion, QuarantineRecord}
  alias Backfill.Test.TenantRecords

  setup do
    tenant = tenant_fixture()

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
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "persists refund receipt document and version", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, result} = RefundReceiptWorkflow.process(tenant, params)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
    assert version.latest
  end

  test "is idempotent when the payload hash matches", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, first} = RefundReceiptWorkflow.process(tenant, params)
    assert {:ok, second} = RefundReceiptWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = base_payload(connection.id)
    assert {:ok, first} = RefundReceiptWorkflow.process(tenant, params)

    updated = Map.put(params, "total_amount", "200.00")
    assert {:ok, second} = RefundReceiptWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             RefundReceiptWorkflow.process(tenant, %{})

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  defp base_payload(connection_id) do
    %{
      "refund_id" => "ref_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "refund_date" => "2025-01-01T12:00:00Z"
    }
  end
end
