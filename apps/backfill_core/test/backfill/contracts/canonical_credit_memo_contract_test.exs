# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalCreditMemoContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.CreditMemo
  alias Backfill.Contracts.Canonical.CreditMemo, as: CanonicalCreditMemoContract
  alias Backfill.Inbound.Payloads.CreditMemo, as: CreditMemoPayload

  describe "json_schema/0" do
    test "emits nested line item schema" do
      schema = CanonicalCreditMemoContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      assert "source_system" in schema["required"]
      assert "currency" in schema["required"]
      assert "total_amount" in schema["required"]

      properties = schema["properties"]

      assert properties["approval_status"]["enum"] ==
               ~w(draft pending_approval approved rejected void)

      assert properties["document_date"]["format"] == "date"
      assert properties["effective_date"]["format"] == "date"

      lines = schema["properties"]["lines"]
      assert lines["type"] == "array"
      assert lines["items"]["type"] == "object"

      line_properties = lines["items"]["properties"]
      assert Map.has_key?(line_properties, "description")
      assert Map.has_key?(line_properties, "amount")
      assert Map.has_key?(line_properties, "invoice_line_ref")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.CreditMemo.to_map/1 conforms to the canonical credit memo contract" do
      payload_attrs = %{
        "memo_id" => "cm_123",
        "connection_id" => "conn_123",
        "source_system" => "qbo",
        "document_number" => "CM-001",
        "customer_id" => "cust_123",
        "invoice_id" => "inv_123",
        "status" => "open",
        "currency" => "USD",
        "total_amount" => "100.00",
        "issued_at" => "2026-01-01T12:00:00Z",
        "lines" => [
          %{
            "amount" => "100.00",
            "description" => "Returned service",
            "quantity" => "1",
            "unit_amount" => "100.00",
            "invoice_line_ref" => "line_123",
            "reason_code" => "customer_request"
          }
        ],
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = CreditMemoPayload.validate(payload_attrs)
      canonical = CreditMemo.from_payload(validated_payload)
      map_for_export = CreditMemo.to_map(canonical)

      resolved_schema =
        CanonicalCreditMemoContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
