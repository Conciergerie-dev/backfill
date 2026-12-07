# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.DepositWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  alias Ash
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.DepositWorkflow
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

    deposit_account = account!(tenant)

    %{tenant: tenant, connection: connection, deposit_account: deposit_account}
  end

  test "persists deposit document and version", context do
    params = base_payload(context.connection.id, context.deposit_account.id)

    assert {:ok, result} = DepositWorkflow.process(context.tenant, params)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id)
    assert version.latest
  end

  test "is idempotent when the payload hash matches", context do
    params = base_payload(context.connection.id, context.deposit_account.id)

    assert {:ok, first} = DepositWorkflow.process(context.tenant, params)
    assert {:ok, second} = DepositWorkflow.process(context.tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", context do
    params = base_payload(context.connection.id, context.deposit_account.id)
    assert {:ok, first} = DepositWorkflow.process(context.tenant, params)

    updated = Map.put(params, "total_amount", "1000.00")
    assert {:ok, second} = DepositWorkflow.process(context.tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 2
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             DepositWorkflow.process(tenant, %{})

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  defp base_payload(connection_id, deposit_account_id) do
    %{
      "deposit_id" => "dep_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "500.00",
      "deposit_date" => ~D[2025-01-15],
      "deposit_to_account_id" => deposit_account_id,
      "memo" => "Weekly deposit"
    }
  end

  defp account!(tenant) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "deposit-workflow-bank-#{System.unique_integer([:positive])}",
        name: "Deposit Workflow Bank",
        type: "asset",
        sub_type: "bank",
        active: true
      },
      tenant: tenant.id,
      authorize?: false
    )
  end
end
