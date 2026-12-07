# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.VendorCreditSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.VendorCredit
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.VendorCredit, as: VendorCreditPayload

  setup do
    schema =
      :vendor_credit
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated vendor credit schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:vendor_credit)
  end

  test "canonical vendor credit matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "credit_id" => "vc_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "document_number" => "VC-001",
      "vendor_id" => "vnd_123",
      "status" => "open",
      "approval_status" => "pending_approval",
      "memo" => "Vendor credit note",
      "currency" => "USD",
      "total_amount" => "150.00",
      "document_date" => "2023-08-02",
      "effective_date" => "2023-08-03",
      "credit_date" => "2023-08-01",
      "lines" => [
        %{
          "description" => "Vendor refund",
          "amount" => "150.00",
          "class_id" => "class-procurement",
          "location_id" => "loc-branch",
          "dimensions" => %{"class" => "Procurement", "location" => "Branch"}
        }
      ]
    }

    {:ok, validated_payload} = VendorCreditPayload.validate(payload_attrs)
    canonical = VendorCredit.from_payload(validated_payload)
    map_for_export = VendorCredit.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "vc_123"
    assert canonical.approval_status == "pending_approval"
    assert canonical.document_date == ~D[2023-08-02]
    assert canonical.effective_date == ~D[2023-08-03]
    assert map_for_export["approval_status"] == "pending_approval"
    assert map_for_export["document_date"] == "2023-08-02"
    assert map_for_export["effective_date"] == "2023-08-03"
    assert canonical.memo == "Vendor credit note"
    assert map_for_export["memo"] == "Vendor credit note"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-procurement"
    assert line["location_id"] == "loc-branch"
    assert line["dimensions"] == %{"class" => "Procurement", "location" => "Branch"}
  end
end
