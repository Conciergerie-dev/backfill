# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorCreditWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.VendorCreditWorkflow
  alias Backfill.Test.TenantRecords

  alias Backfill.Resources.{
    CanonicalVersion,
    DocumentLine,
    Finance.VendorCredit,
    QuarantineRecord
  }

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

  test "persists vendor credit document and version", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, result} = VendorCreditWorkflow.process(tenant, params)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
    assert version.latest

    lines =
      DocumentLine
      |> where([l], l.version_id == ^version.id)
      |> then(&TenantRecords.all(tenant.id, &1))

    assert length(lines) == 2
  end

  test "is idempotent when the payload hash matches", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, first} = VendorCreditWorkflow.process(tenant, params)
    assert {:ok, second} = VendorCreditWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = base_payload(connection.id)
    assert {:ok, first} = VendorCreditWorkflow.process(tenant, params)

    updated = Map.put(params, "total_amount", "200.00")
    assert {:ok, second} = VendorCreditWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
  end

  test "preserves application balances when an existing vendor credit is re-ingested", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)
    assert {:ok, result} = VendorCreditWorkflow.process(tenant, params)

    credit = Ash.get!(VendorCredit, result.document_id, tenant: tenant.id, authorize?: false)

    Ash.update!(credit, %{amount_applied: Decimal.new("40.00")},
      action: :update_application_balance,
      tenant: tenant.id,
      authorize?: false
    )

    updated_params =
      params
      |> Map.put("document_number", "VC-001-EDITED")
      |> Map.put("total_amount", "200.00")

    assert {:ok, second} = VendorCreditWorkflow.process(tenant, updated_params)

    reloaded = Ash.get!(VendorCredit, second.document_id, tenant: tenant.id, authorize?: false)

    assert Decimal.equal?(reloaded.amount_applied, Decimal.new("40.00"))
    assert Decimal.equal?(reloaded.amount_remaining, Decimal.new("160.00"))
    assert reloaded.application_status == :partially_applied
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             VendorCreditWorkflow.process(tenant, %{})

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  defp base_payload(connection_id) do
    %{
      "credit_id" => "vc_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "credit_date" => "2025-01-01",
      "lines" => [
        %{
          "amount" => "60.00",
          "description" => "Damaged goods",
          "quantity" => "1",
          "unit_amount" => "60.00"
        },
        %{
          "amount" => "40.00",
          "description" => "Vendor allowance",
          "quantity" => "1",
          "unit_amount" => "40.00"
        }
      ]
    }
  end
end
