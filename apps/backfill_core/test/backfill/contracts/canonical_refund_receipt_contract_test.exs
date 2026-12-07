# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalRefundReceiptContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.RefundReceipt
  alias Backfill.Contracts.Canonical.RefundReceipt, as: CanonicalRefundReceiptContract
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload

  describe "json_schema/0" do
    test "emits nested line item schema" do
      schema = CanonicalRefundReceiptContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      assert "source_system" in schema["required"]
      refute "connection_id" in schema["required"]
      assert "currency" in schema["required"]
      assert "total_amount" in schema["required"]
      assert Map.has_key?(schema["properties"], "document_date")
      assert Map.has_key?(schema["properties"], "effective_date")

      assert schema["properties"]["source_id"]["description"] =~ "Stable external record ID"
      assert schema["properties"]["connection_id"]["description"] =~ "tenant connection ID"

      lines = schema["properties"]["lines"]
      assert lines["type"] == "array"
      assert lines["items"]["type"] == "object"

      line_properties = lines["items"]["properties"]
      assert Map.has_key?(line_properties, "description")
      assert Map.has_key?(line_properties, "amount")
      assert Map.has_key?(line_properties, "payment_line_ref")
      assert Map.has_key?(line_properties, "charge_line_ref")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.RefundReceipt.to_map/1 conforms to the canonical refund receipt contract" do
      payload_attrs = %{
        "refund_id" => "ref_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "document_number" => "RR-001",
        "customer_id" => "cust_123",
        "payment_id" => "pay_123",
        "charge_id" => "ch_123",
        "status" => "succeeded",
        "reason" => "requested_by_customer",
        "currency" => "USD",
        "total_amount" => "20.00",
        "document_date" => "2026-01-02",
        "effective_date" => "2026-01-03",
        "refund_date" => "2026-01-01T12:00:00Z",
        "dimensions" => %{"region" => "west"},
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = RefundReceiptPayload.validate(payload_attrs)
      canonical = RefundReceipt.from_payload(validated_payload)
      map_for_export = RefundReceipt.to_map(canonical)

      assert map_for_export["document_date"] == "2026-01-02"
      assert map_for_export["effective_date"] == "2026-01-03"

      resolved_schema =
        CanonicalRefundReceiptContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
