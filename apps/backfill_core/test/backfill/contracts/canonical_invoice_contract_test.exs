# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalInvoiceContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Invoice
  alias Backfill.Contracts.Canonical.Invoice, as: CanonicalInvoiceContract
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload

  describe "json_schema/0" do
    test "emits nested line schema and first-class rollup fields" do
      schema = CanonicalInvoiceContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      refute "connection_id" in schema["required"]
      assert "lines" in schema["required"]

      assert schema["properties"]["source_id"]["description"] =~ "Stable external record ID"
      assert schema["properties"]["connection_id"]["description"] =~ "tenant connection ID"

      lines = schema["properties"]["lines"]
      assert lines["type"] == "array"
      assert lines["items"]["type"] == "object"
      assert "amount" in lines["items"]["required"]
      assert "description" in lines["items"]["required"]

      assert get_in(lines, ["items", "properties", "line_number", "description"]) =~
               "display order"

      assert get_in(lines, ["items", "properties", "detail", "type"]) == "object"

      assert get_in(lines, ["items", "properties", "detail", "description"]) =~
               "Typed line-detail payload"

      assert get_in(lines, ["items", "properties", "detail", "properties", "type", "enum"]) == [
               "item",
               "discount",
               "subtotal",
               "description_only"
             ]

      assert get_in(lines, ["items", "properties", "detail", "properties", "type", "description"]) =~
               "Line-detail variant"

      refute Map.has_key?(schema["properties"], "totals")
      assert Map.has_key?(schema["properties"], "subtotal")
      assert Map.has_key?(schema["properties"], "tax_amount")
      assert Map.has_key?(schema["properties"], "discount_amount")
      assert Map.has_key?(schema["properties"], "total_amount")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.Invoice.to_map/1 conforms to the canonical invoice contract" do
      payload_attrs = %{
        "invoice_id" => "inv_123",
        "source_id" => "inv_123",
        "connection_id" => "conn_123",
        "currency" => "USD",
        "total_amount" => "100.00",
        "lines" => [
          %{
            "description" => "Line 1",
            "amount" => "100.00",
            "sku" => "abc"
          }
        ],
        "issued_at" => DateTime.utc_now(),
        "source_system" => "stripe"
      }

      {:ok, validated_payload} = InvoicePayload.validate(payload_attrs)
      canonical = Invoice.from_payload(validated_payload)
      map_for_export = Invoice.to_map(canonical)

      resolved_schema =
        CanonicalInvoiceContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
