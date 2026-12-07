# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalVendorCreditContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.VendorCredit
  alias Backfill.Contracts.Canonical.VendorCredit, as: CanonicalVendorCreditContract
  alias Backfill.Inbound.Payloads.VendorCredit, as: VendorCreditPayload

  describe "json_schema/0" do
    test "emits workflow and normalized date fields" do
      schema = CanonicalVendorCreditContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      assert "currency" in schema["required"]
      assert "total_amount" in schema["required"]
      assert Map.has_key?(schema["properties"], "approval_status")
      assert Map.has_key?(schema["properties"], "document_date")
      assert Map.has_key?(schema["properties"], "effective_date")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.VendorCredit.to_map/1 conforms to the canonical vendor credit contract" do
      payload_attrs = %{
        "credit_id" => "vc_123",
        "connection_id" => "conn_123",
        "source_system" => "qbo",
        "document_number" => "VC-001",
        "vendor_id" => "vendor_123",
        "status" => "open",
        "approval_status" => "approved",
        "currency" => "USD",
        "total_amount" => "150.00",
        "document_date" => "2026-04-02",
        "effective_date" => "2026-04-03",
        "credit_date" => "2026-04-01",
        "lines" => [
          %{
            "amount" => "150.00",
            "description" => "Damaged goods credit",
            "quantity" => "1",
            "unit_amount" => "150.00",
            "account_code" => "5000"
          }
        ],
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = VendorCreditPayload.validate(payload_attrs)
      canonical = VendorCredit.from_payload(validated_payload)
      map_for_export = VendorCredit.to_map(canonical)

      assert map_for_export["approval_status"] == "approved"
      assert map_for_export["document_date"] == "2026-04-02"
      assert map_for_export["effective_date"] == "2026-04-03"

      resolved_schema =
        CanonicalVendorCreditContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
