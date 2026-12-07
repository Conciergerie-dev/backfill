# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.ItemReceiptSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.ItemReceipt
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.ItemReceipt, as: ItemReceiptPayload

  setup do
    schema =
      :item_receipt
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated item receipt schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:item_receipt)
  end

  test "canonical item receipt matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "receipt_id" => "ir_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "document_number" => "IR-001",
      "vendor_id" => "vnd_123",
      "purchase_order_id" => "po_123",
      "total_amount" => "42.50",
      "currency" => "USD",
      "subsidiary_id" => "sub_1",
      "status" => "received",
      "received_date" => "2023-07-05",
      "lines" => [
        %{
          "line_ref" => "ir_line_1",
          "product_id" => "item_123",
          "sku" => "WIDGET",
          "description" => "Received widgets",
          "quantity" => "5",
          "unit_cost" => "8.50",
          "location_id" => "loc_1",
          "account_id" => "acct_inventory",
          "class_id" => "class_wholesale",
          "dimensions" => %{"department" => "warehouse"},
          "metadata" => %{"lot" => "L1"}
        }
      ]
    }

    {:ok, validated_payload} = ItemReceiptPayload.validate(payload_attrs)
    canonical = ItemReceipt.from_payload(validated_payload)
    map_for_export = ItemReceipt.to_map(canonical)

    assert map_for_export["receipt_id"] == "ir_123"
    assert map_for_export["source_id"] == "ir_123"
    assert map_for_export["total_amount"] == "42.50"
    assert map_for_export["currency"] == "USD"
    assert map_for_export["subsidiary_id"] == "sub_1"
    assert [line] = map_for_export["lines"]
    assert line["line_number"] == 1
    assert line["product_id"] == "item_123"
    assert line["quantity"] == "5"
    assert line["unit_cost"] == "8.50"
    assert line["location_id"] == "loc_1"
    assert line["account_id"] == "acct_inventory"
    assert line["class_id"] == "class_wholesale"
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end
end
