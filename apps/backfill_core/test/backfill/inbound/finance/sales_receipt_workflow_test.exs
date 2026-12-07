# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.SalesReceiptWorkflowTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.TenantsFixtures

  alias Ash
  alias Backfill.Domains.Finance
  alias Backfill.Inbound.Finance.SalesReceiptWorkflow
  alias Backfill.Resources.{CanonicalVersion, QuarantineRecord}
  alias Backfill.Resources.Finance.SalesReceipt
  alias Backfill.Test.TenantRecords
  require Ash.Query

  setup do
    tenant = tenant_fixture(with_default_chart: true)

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

  test "persists sales receipt document and version", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, result} = SalesReceiptWorkflow.process(tenant, params)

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

    assert {:ok, first} = SalesReceiptWorkflow.process(tenant, params)
    assert {:ok, second} = SalesReceiptWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = base_payload(connection.id)
    assert {:ok, first} = SalesReceiptWorkflow.process(tenant, params)

    updated = Map.put(params, "total_amount", "200.00")
    assert {:ok, second} = SalesReceiptWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
  end

  test "approved connector lifecycle survives ingest and re-sync", %{
    tenant: tenant,
    connection: connection
  } do
    source_id =
      "lightspeed_retail:retailer-1:sale:sale-#{System.unique_integer([:positive])}"

    payload =
      connection.id
      |> base_payload()
      |> Map.merge(%{
        "receipt_id" => source_id,
        "source_id" => source_id,
        "source_system" => "lightspeed_retail",
        "document_number" => "R-1001",
        "status" => "closed",
        "approval_status" => "approved",
        "metadata" => %{
          "lightspeed_retail" => %{
            "provenance" => %{
              "retailerId" => "retailer-1",
              "saleId" => "sale-1",
              "version" => 12,
              "stream" => "sales.poll"
            }
          }
        }
      })

    assert {:ok, first} = SalesReceiptWorkflow.process(tenant, payload)

    assert TenantRecords.get!(tenant.id, SalesReceipt, first.document_id).approval_status ==
             :approved

    assert {:ok, second} =
             SalesReceiptWorkflow.process(
               tenant,
               Map.put(payload, "total_amount", "125.00")
             )

    assert second.document_id == first.document_id

    assert TenantRecords.get!(tenant.id, SalesReceipt, second.document_id).approval_status ==
             :approved
  end

  test "paid and pending connector statuses map explicitly", %{
    tenant: tenant,
    connection: connection
  } do
    for {source_system, status, expected} <- [
          {"adobe_commerce", "paid", :approved},
          {"connector_pending", "pending", :pending_approval}
        ] do
      payload =
        connection.id
        |> base_payload()
        |> Map.merge(%{
          "receipt_id" => "#{source_system}-#{System.unique_integer([:positive])}",
          "source_system" => source_system,
          "status" => status
        })

      assert {:ok, result} = SalesReceiptWorkflow.process(tenant, payload)

      assert TenantRecords.get!(tenant.id, SalesReceipt, result.document_id).approval_status ==
               expected
    end
  end

  test "approve appends canonical evidence and enqueues policy evaluation", %{
    tenant: tenant,
    connection: connection
  } do
    payload =
      connection.id
      |> base_payload()
      |> Map.put("status", "draft")
      |> Map.put("approval_status", "draft")

    assert {:ok, created} = SalesReceiptWorkflow.process(tenant, payload)
    receipt = Finance.get_sales_receipt!(created.document_id, tenant: tenant.id)

    assert {:ok, submitted} =
             SalesReceiptWorkflow.submit(receipt, tenant: tenant.id)

    assert {:ok, approved} =
             SalesReceiptWorkflow.approve(submitted, tenant: tenant.id)

    assert approved.approval_status == :approved

    versions =
      CanonicalVersion
      |> Ash.Query.filter(document_id == ^approved.id)
      |> Ash.read!(tenant: tenant.id, authorize?: false)

    assert length(versions) == 3
    latest = Enum.find(versions, & &1.latest)
    assert latest.payload["approval_status"] == "approved"

    assert_enqueued(
      worker: Backfill.Workers.RunPoliciesWorker,
      args: %{version_id: latest.id, tenant_id: tenant.id}
    )
  end

  test "preserves nil connection identity when defaulting is disabled", %{tenant: tenant} do
    source_id = "bank_txn:#{Ecto.UUID.generate()}"

    existing =
      Ash.create!(
        SalesReceipt,
        %{
          tenant_id: tenant.id,
          connection_id: nil,
          source_system: "bank_import",
          source_id: source_id,
          document_type: "finance.sales_receipt.manual",
          amount: Decimal.new("100.00"),
          total_amount: Decimal.new("100.00"),
          currency: "USD",
          receipt_date: ~D[2025-01-01],
          approval_status: :approved
        },
        tenant: tenant.id,
        authorize?: false
      )

    payload = %{
      "receipt_id" => source_id,
      "source_id" => source_id,
      "source_system" => "bank_import",
      "connection_id" => nil,
      "currency" => "USD",
      "total_amount" => "125.00",
      "receipt_date" => "2025-01-02",
      "status" => "approved"
    }

    assert {:ok, result} =
             SalesReceiptWorkflow.process(tenant, payload, default_connection?: false)

    assert result.document_id == existing.id

    assert {:ok, receipts} =
             Finance.find_sales_receipt_by_source(source_id, tenant: tenant.id, authorize?: false)

    assert [%{id: id, connection_id: nil, total_amount: total_amount}] = receipts
    assert id == existing.id
    assert Decimal.equal?(total_amount, Decimal.new("125.00"))
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             SalesReceiptWorkflow.process(tenant, %{})

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  defp base_payload(connection_id) do
    %{
      "receipt_id" => "sr_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "receipt_date" => "2025-01-01"
    }
  end
end
