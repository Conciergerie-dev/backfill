# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PurchaseOrderWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Ash
  alias Backfill.Actor
  alias Backfill.Canonical.PurchaseOrder
  alias Backfill.Documents.VersionedLineItems
  alias Backfill.Domains.{Document, Ledger, Procurement}
  alias Backfill.Inbound.Finance.PurchaseOrderWorkflow
  alias Backfill.Resources.{CanonicalVersion, DocumentLine, QuarantineRecord}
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

  test "persists purchase order document and version", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, result} = PurchaseOrderWorkflow.process(tenant, params)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
    assert version.latest

    lines =
      DocumentLine
      |> where([l], l.version_id == ^version.id)
      |> order_by([l], asc: l.line_number)
      |> then(&TenantRecords.all(tenant.id, &1))

    assert length(lines) == 2
    assert hd(lines).dimensions["received_quantity"] == "1"
    assert hd(lines).dimensions["billed_quantity"] == "0"
  end

  test "resolves typed line class and location refs before persistence", %{
    tenant: tenant,
    connection: connection
  } do
    {:ok, class} =
      Ledger.create_canonical_class(
        %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "class-retail",
          name: "Retail",
          fully_qualified_name: "Segments:Retail"
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, location} =
      Ledger.create_canonical_location(
        %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "loc-warehouse",
          name: "Warehouse"
        },
        tenant: tenant.id,
        authorize?: false
      )

    params =
      connection.id
      |> base_payload()
      |> put_in(["lines", Access.at(0), "class_id"], "class-retail")
      |> put_in(["lines", Access.at(0), "location_id"], "Warehouse")
      |> put_in(["lines", Access.at(0), "dimensions"], %{
        "class" => "legacy",
        "location" => "legacy"
      })
      |> put_in(["lines", Access.at(1), "dimensions"], %{
        "class" => "Segments:Retail",
        "location" => "loc-warehouse"
      })

    assert {:ok, result} = PurchaseOrderWorkflow.process(tenant, params)

    line =
      DocumentLine
      |> where([l], l.version_id == ^result.document_version_id and l.line_number == 1)
      |> then(&TenantRecords.one!(tenant.id, &1))

    assert line.dimensions["class_id"] == class.id
    assert line.dimensions["class"] == "Segments:Retail"
    assert line.dimensions["location_id"] == location.id
    assert line.dimensions["location"] == "Warehouse"

    dimension_only_line =
      DocumentLine
      |> where([l], l.version_id == ^result.document_version_id and l.line_number == 2)
      |> then(&TenantRecords.one!(tenant.id, &1))

    assert dimension_only_line.dimensions["class_id"] == class.id
    assert dimension_only_line.dimensions["class"] == "Segments:Retail"
    assert dimension_only_line.dimensions["location_id"] == location.id
    assert dimension_only_line.dimensions["location"] == "Warehouse"
  end

  test "rejects unresolved explicit typed segment refs", %{
    tenant: tenant,
    connection: connection
  } do
    params =
      connection.id
      |> base_payload()
      |> put_in(["lines", Access.at(0), "class_id"], "missing-class")

    assert {:error, {:processing_failed, %{reason: "persistence_failed", detail: detail}}} =
             PurchaseOrderWorkflow.process(tenant, params)

    assert inspect(detail) =~ "invalid_line_segment"
    assert inspect(detail) =~ "missing-class"
  end

  test "keeps unmatched legacy segment dimensions free-form", %{
    tenant: tenant,
    connection: connection
  } do
    params =
      connection.id
      |> base_payload()
      |> put_in(["lines", Access.at(0), "dimensions"], %{
        "class" => "Unmapped Legacy Class",
        "location" => "Unmapped Legacy Location"
      })

    assert {:ok, result} = PurchaseOrderWorkflow.process(tenant, params)

    line =
      DocumentLine
      |> where([l], l.version_id == ^result.document_version_id and l.line_number == 1)
      |> then(&TenantRecords.one!(tenant.id, &1))

    assert line.dimensions["class"] == "Unmapped Legacy Class"
    assert line.dimensions["location"] == "Unmapped Legacy Location"
    refute Map.has_key?(line.dimensions, "class_id")
    refute Map.has_key?(line.dimensions, "location_id")
  end

  test "is idempotent when the payload hash matches", %{
    tenant: tenant,
    connection: connection
  } do
    params = base_payload(connection.id)

    assert {:ok, first} = PurchaseOrderWorkflow.process(tenant, params)
    assert {:ok, second} = PurchaseOrderWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = base_payload(connection.id)
    assert {:ok, first} = PurchaseOrderWorkflow.process(tenant, params)

    updated = Map.put(params, "total_amount", "200.00")
    assert {:ok, second} = PurchaseOrderWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
  end

  test "editing an order removes a line from the latest version and preserves its history", %{
    tenant: tenant,
    connection: connection
  } do
    actor = Actor.for_api_client(tenant, scopes: ["finance:read", "finance:write"])
    opts = [tenant: tenant.id, actor: actor]

    payload =
      base_payload(connection.id)
      |> put_in(["lines", Access.at(0), "line_key"], "kept")
      |> put_in(["lines", Access.at(1), "line_key"], "removed")

    {:ok, first} = PurchaseOrderWorkflow.process(tenant, payload, opts)
    order = Procurement.get_canonical_purchase_order!(first.document_id, opts)
    total = Decimal.new("125")

    assert {:ok, _} =
             VersionedLineItems.update_with_lines(
               order,
               %{total_amount: total},
               tenant.id,
               actor,
               fn updated ->
                 %PurchaseOrder{
                   currency: updated.currency,
                   total_amount: updated.total_amount,
                   line_items: [
                     %PurchaseOrder.LineItem{
                       line_key: "kept",
                       description: "Edited",
                       amount: total
                     }
                   ]
                 }
               end
             )

    {:ok, latest} = Document.get_latest_document_version(order.id, opts)
    assert latest.parent_version_id == first.document_version_id

    assert [%{line_key: "kept", description: "Edited"}] =
             TenantRecords.all(tenant.id, where(DocumentLine, version_id: ^latest.id))

    assert TenantRecords.count(
             tenant.id,
             where(DocumentLine, version_id: ^first.document_version_id)
           ) == 2
  end

  test "a rejected line rolls back the edited header, version and policy enqueue", %{
    tenant: tenant,
    connection: connection
  } do
    actor = Actor.for_api_client(tenant, scopes: ["finance:read", "finance:write"])
    opts = [tenant: tenant.id, actor: actor]
    {:ok, first} = PurchaseOrderWorkflow.process(tenant, base_payload(connection.id), opts)
    order = Procurement.get_canonical_purchase_order!(first.document_id, opts)
    jobs = from(job in Oban.Job, where: fragment("?->>'tenant_id' = ?", job.args, ^tenant.id))
    job_count = Repo.aggregate(jobs, :count, :id)
    missing = Ecto.UUID.generate()

    assert {:error, {:invalid_line_segment, :class_id, ^missing, :not_found}} =
             VersionedLineItems.update_with_lines(
               order,
               %{document_number: "PO-EDIT"},
               tenant.id,
               actor,
               fn edited ->
                 %PurchaseOrder{
                   document_number: edited.document_number,
                   currency: edited.currency,
                   line_items: [
                     %PurchaseOrder.LineItem{class_id: missing, amount: Decimal.new("100")}
                   ]
                 }
               end
             )

    assert Procurement.get_canonical_purchase_order!(order.id, opts).document_number == "PO-001"
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
    assert TenantRecords.count(tenant.id, DocumentLine) == 2
    assert Repo.aggregate(jobs, :count, :id) == job_count
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             PurchaseOrderWorkflow.process(tenant, %{})

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  defp base_payload(connection_id) do
    %{
      "po_id" => "po_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "1000.00",
      "status" => "open",
      "document_number" => "PO-001",
      "issued_at" => ~U[2025-01-01 12:00:00Z],
      "lines" => [
        %{
          "amount" => "800.00",
          "description" => "Widgets",
          "quantity" => "4",
          "unit_amount" => "200.00",
          "received_quantity" => "1",
          "billed_quantity" => "0"
        },
        %{
          "amount" => "200.00",
          "description" => "Shipping",
          "quantity" => "1",
          "unit_amount" => "200.00"
        }
      ]
    }
  end
end
