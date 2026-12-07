# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalSalesOrderContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesOrder
  alias Backfill.Contracts.Canonical.SalesOrder, as: CanonicalSalesOrderContract
  alias Backfill.Inbound.Payloads.SalesOrder, as: SalesOrderPayload

  describe "json_schema/0" do
    test "emits nested line item schema" do
      schema = CanonicalSalesOrderContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      assert "source_system" in schema["required"]
      refute "connection_id" in schema["required"]
      assert "currency" in schema["required"]
      assert "total_amount" in schema["required"]

      assert schema["properties"]["source_id"]["description"] =~ "Stable external record ID"
      assert schema["properties"]["connection_id"]["description"] =~ "tenant connection ID"

      assert schema["properties"]["status"]["enum"] == [
               "draft",
               "open",
               "partially_fulfilled",
               "fulfilled",
               "partially_invoiced",
               "invoiced",
               "closed",
               "canceled",
               "void"
             ]

      lines = schema["properties"]["lines"]
      assert lines["type"] == "array"
      assert lines["items"]["type"] == "object"

      line_properties = lines["items"]["properties"]
      assert Map.has_key?(line_properties, "description")
      assert Map.has_key?(line_properties, "amount")
      assert Map.has_key?(line_properties, "quote_line_ref")
      assert Map.has_key?(line_properties, "billing_period_start")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.SalesOrder.to_map/1 conforms to the canonical sales order contract" do
      payload_attrs = %{
        "order_id" => "ord_123",
        "connection_id" => "conn_123",
        "source_system" => "shopify",
        "document_number" => "SO-001",
        "customer_id" => "cust_123",
        "status" => "draft",
        "approval_status" => "pending_approval",
        "currency" => "USD",
        "total_amount" => "250.00",
        "issued_at" => "2026-01-01T12:00:00Z",
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = SalesOrderPayload.validate(payload_attrs)
      canonical = SalesOrder.from_payload(validated_payload)
      map_for_export = SalesOrder.to_map(canonical)

      resolved_schema =
        CanonicalSalesOrderContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
      assert map_for_export["approval_status"] == "pending_approval"
    end
  end
end
