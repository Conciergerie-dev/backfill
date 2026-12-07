# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.SalesOrderSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.SalesOrder
  alias Backfill.Inbound.Payloads.SalesOrder, as: SalesOrderPayload

  @schema_path Application.app_dir(:backfill_core, "priv/schemas/finance/sales_order/v1.json")

  setup do
    schema =
      @schema_path
      |> File.read!()
      |> Jason.decode!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "canonical sales order matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "order_id" => "ord_123",
      "connection_id" => "conn_123",
      "source_system" => "shopify",
      "document_number" => "SO-001",
      "customer_id" => "cust_123",
      "status" => "partially_fulfilled",
      "approval_status" => "pending_approval",
      "memo" => "Sales order note",
      "currency" => "USD",
      "total_amount" => "250.00",
      "issued_at" => DateTime.utc_now(),
      "lines" => [
        %{
          "description" => "Implementation services",
          "amount" => "250.00",
          "class_id" => "class-services",
          "location_id" => "loc-central",
          "dimensions" => %{"class" => "Services", "location" => "Central"}
        }
      ]
    }

    {:ok, validated_payload} = SalesOrderPayload.validate(payload_attrs)
    canonical = SalesOrder.from_payload(validated_payload)
    map_for_export = SalesOrder.to_map(canonical)

    assert canonical.memo == "Sales order note"
    assert canonical.status == "partially_fulfilled"
    assert canonical.approval_status == "pending_approval"
    assert map_for_export["memo"] == "Sales order note"
    assert map_for_export["status"] == "partially_fulfilled"
    assert map_for_export["approval_status"] == "pending_approval"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-services"
    assert line["location_id"] == "loc-central"
    assert line["dimensions"] == %{"class" => "Services", "location" => "Central"}
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end

  test "normalizes common external lifecycle status aliases" do
    canonical =
      SalesOrder.from_payload(%SalesOrderPayload{
        order_id: "ord_cancelled",
        source_id: "ord_cancelled",
        connection_id: "conn_123",
        source_system: "shopify",
        status: "cancelled",
        currency: "USD",
        total_amount: "10.00",
        lines: []
      })

    assert canonical.status == "canceled"
  end
end
