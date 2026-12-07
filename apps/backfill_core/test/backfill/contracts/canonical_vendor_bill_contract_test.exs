# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalVendorBillContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.VendorBill
  alias Backfill.Contracts.Canonical.VendorBill, as: CanonicalVendorBillContract
  alias Backfill.Inbound.Payloads.VendorBill, as: VendorBillPayload

  describe "json_schema/0" do
    test "emits nested line item schema" do
      schema = CanonicalVendorBillContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      refute "connection_id" in schema["required"]
      assert "vendor_id" in schema["required"]
      assert "total_amount" in schema["required"]

      assert schema["properties"]["source_id"]["description"] =~ "Stable external record ID"
      assert schema["properties"]["connection_id"]["description"] =~ "tenant connection ID"

      lines = schema["properties"]["lines"]
      assert lines["type"] == "array"
      assert lines["items"]["type"] == "object"

      line_properties = lines["items"]["properties"]
      assert Map.has_key?(line_properties, "description")
      assert Map.has_key?(line_properties, "amount")
      assert Map.has_key?(line_properties, "account_code")
      assert Map.has_key?(schema["properties"], "approval_status")
      assert Map.has_key?(schema["properties"], "document_date")
      assert Map.has_key?(schema["properties"], "effective_date")
      assert Map.has_key?(schema["properties"], "is_1099_eligible")
      assert Map.has_key?(schema["properties"], "form_1099_type")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.VendorBill.to_map/1 conforms to the canonical vendor bill contract" do
      payload_attrs = %{
        "bill_id" => "bill_123",
        "connection_id" => "conn_123",
        "source_system" => "qbo",
        "vendor_id" => "vendor_123",
        "document_number" => "VB-001",
        "status" => "approved",
        "approval_status" => "approved",
        "currency" => "USD",
        "total_amount" => "500.00",
        "document_date" => "2026-01-02",
        "effective_date" => "2026-01-03",
        "bill_date" => "2026-01-01",
        "due_date" => "2026-01-31",
        "is_1099_eligible" => true,
        "form_1099_type" => "1099-NEC",
        "lines" => [
          %{
            "amount" => "500.00",
            "description" => "Consulting services",
            "quantity" => "1",
            "unit_amount" => "500.00",
            "account_code" => "6000"
          }
        ],
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = VendorBillPayload.validate(payload_attrs)
      canonical = VendorBill.from_payload(validated_payload)
      map_for_export = VendorBill.to_map(canonical)

      assert map_for_export["approval_status"] == "approved"
      assert map_for_export["document_date"] == "2026-01-02"
      assert map_for_export["effective_date"] == "2026-01-03"
      assert map_for_export["is_1099_eligible"] == true
      assert map_for_export["form_1099_type"] == "1099-NEC"

      resolved_schema =
        CanonicalVendorBillContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
