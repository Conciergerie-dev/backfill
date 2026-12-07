# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.InventoryAdjustmentSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.InventoryAdjustment
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.InventoryAdjustment, as: InventoryAdjustmentPayload

  setup do
    schema =
      :inventory_adjustment
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated inventory adjustment schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:inventory_adjustment)
  end

  test "canonical inventory adjustment matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "adjustment_id" => "ia_123",
      "connection_id" => "conn_123",
      "source_system" => "netsuite",
      "document_number" => "IA-001",
      "adjustment_account_id" => "acc_999",
      "total_amount" => "125.00",
      "currency" => "USD",
      "subsidiary_id" => "sub_1",
      "status" => "posted",
      "adjustment_date" => "2023-09-01",
      "lines" => [
        %{
          "line_ref" => "ia_line_1",
          "product_id" => "item_123",
          "sku" => "WIDGET",
          "description" => "Cycle count correction",
          "quantity_before" => "10",
          "quantity_after" => "15",
          "quantity_adjusted" => "5",
          "unit_cost" => "25.00",
          "amount" => "125.00",
          "account_id" => "acct_inventory_adjustment",
          "location_id" => "loc_1",
          "class_id" => "class_wholesale",
          "dimensions" => %{"department" => "warehouse"},
          "metadata" => %{"count_id" => "cc_1"}
        }
      ]
    }

    {:ok, validated_payload} = InventoryAdjustmentPayload.validate(payload_attrs)
    canonical = InventoryAdjustment.from_payload(validated_payload)
    map_for_export = InventoryAdjustment.to_map(canonical)

    assert map_for_export["adjustment_id"] == "ia_123"
    assert map_for_export["source_id"] == "ia_123"
    assert map_for_export["total_amount"] == "125.00"
    assert map_for_export["currency"] == "USD"
    assert map_for_export["subsidiary_id"] == "sub_1"
    assert [line] = map_for_export["lines"]
    assert line["line_number"] == 1
    assert line["product_id"] == "item_123"
    assert line["quantity_before"] == "10"
    assert line["quantity_after"] == "15"
    assert line["quantity_adjusted"] == "5"
    assert line["unit_cost"] == "25.00"
    assert line["amount"] == "125.00"
    assert line["account_id"] == "acct_inventory_adjustment"
    assert line["location_id"] == "loc_1"
    assert line["class_id"] == "class_wholesale"
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end
end
