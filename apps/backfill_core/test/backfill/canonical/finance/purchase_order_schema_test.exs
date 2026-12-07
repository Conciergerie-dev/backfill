# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.PurchaseOrderSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.PurchaseOrder
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.PurchaseOrder, as: PurchaseOrderPayload

  setup do
    schema =
      :purchase_order
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated purchase order schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:purchase_order)
  end

  test "canonical purchase order matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "po_id" => "po_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "document_number" => "PO-001",
      "vendor_id" => "vnd_123",
      "status" => "open",
      "memo" => "Purchasing note",
      "currency" => "USD",
      "total_amount" => "5000.00",
      "issued_at" => DateTime.utc_now(),
      "expected_date" => "2023-07-01",
      "lines" => [
        %{
          "description" => "Office equipment",
          "amount" => "5000.00",
          "quantity" => "10",
          "received_quantity" => "4",
          "billed_quantity" => "2",
          "class_id" => "class-admin",
          "location_id" => "loc-warehouse",
          "dimensions" => %{"class" => "Admin", "location" => "Warehouse"}
        }
      ]
    }

    {:ok, validated_payload} = PurchaseOrderPayload.validate(payload_attrs)
    canonical = PurchaseOrder.from_payload(validated_payload)
    map_for_export = PurchaseOrder.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "po_123"
    assert canonical.memo == "Purchasing note"
    assert map_for_export["memo"] == "Purchasing note"
    assert [line] = map_for_export["lines"]
    assert line["received_quantity"] == "4"
    assert line["billed_quantity"] == "2"
    assert line["class_id"] == "class-admin"
    assert line["location_id"] == "loc-warehouse"
    assert line["dimensions"] == %{"class" => "Admin", "location" => "Warehouse"}
  end
end
