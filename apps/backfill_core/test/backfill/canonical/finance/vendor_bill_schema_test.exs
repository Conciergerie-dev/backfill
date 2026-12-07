# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.VendorBillSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.VendorBill
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.VendorBill, as: VendorBillPayload

  @schema_path Application.app_dir(:backfill_core, "priv/schemas/finance/vendor_bill/v1.json")

  setup do
    schema =
      @schema_path
      |> File.read!()
      |> Jason.decode!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated vendor bill schema artifact is up to date" do
    artifact =
      @schema_path
      |> File.read!()
      |> Jason.decode!()

    assert artifact == SchemaArtifacts.schema!(:vendor_bill)
  end

  test "canonical vendor bill matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "bill_id" => "bill_123",
      "connection_id" => "conn_123",
      "vendor_id" => "vnd_123",
      "document_number" => "INV-001",
      "approval_status" => "pending_approval",
      "memo" => "Vendor bill note",
      "currency" => "USD",
      "total_amount" => "500.00",
      "document_date" => "2023-01-02",
      "effective_date" => "2023-01-03",
      "bill_date" => "2023-01-01",
      "due_date" => "2023-01-31",
      "is_1099_eligible" => true,
      "form_1099_type" => "1099-NEC",
      "lines" => [
        %{
          "description" => "Contractor services",
          "amount" => "500.00",
          "class_id" => "class-ops",
          "location_id" => "loc-hq",
          "dimensions" => %{"class" => "Operations", "location" => "HQ"}
        }
      ]
    }

    {:ok, validated_payload} = VendorBillPayload.validate(payload_attrs)
    canonical = VendorBill.from_payload(validated_payload)
    map_for_export = VendorBill.to_map(canonical)

    assert canonical.approval_status == "pending_approval"
    assert canonical.document_date == ~D[2023-01-02]
    assert canonical.effective_date == ~D[2023-01-03]
    assert map_for_export["approval_status"] == "pending_approval"
    assert map_for_export["document_date"] == "2023-01-02"
    assert map_for_export["effective_date"] == "2023-01-03"
    assert canonical.memo == "Vendor bill note"
    assert map_for_export["memo"] == "Vendor bill note"
    assert canonical.is_1099_eligible
    assert canonical.form_1099_type == "1099-NEC"
    assert map_for_export["is_1099_eligible"] == true
    assert map_for_export["form_1099_type"] == "1099-NEC"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-ops"
    assert line["location_id"] == "loc-hq"
    assert line["dimensions"] == %{"class" => "Operations", "location" => "HQ"}
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end

  test "missing remaining balance is derived while an explicit zero is preserved" do
    base = %{
      "bill_id" => "balance-defaults",
      "vendor_id" => "vendor-defaults",
      "currency" => "USD",
      "total_amount" => "100.75",
      "bill_date" => "2026-01-01",
      "status" => "approved"
    }

    for {overrides, expected} <- [
          {%{}, "100.75"},
          {%{"amount_paid" => "40.25"}, "60.50"},
          {%{"amount_paid" => "100.75", "amount_remaining" => "0"}, "0"},
          {%{"amount_paid" => "40.25", "amount_remaining" => "0"}, "0"}
        ] do
      assert {:ok, payload} = VendorBillPayload.validate(Map.merge(base, overrides))
      canonical = VendorBill.from_payload(payload)
      assert Decimal.eq?(canonical.amount_remaining, expected)
      assert Decimal.eq?(VendorBill.to_map(canonical)["amount_remaining"], expected)
    end
  end
end
