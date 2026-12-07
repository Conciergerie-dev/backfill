# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.ItemSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Item
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Product, as: ProductPayload

  setup do
    schema =
      :item
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated item schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:item)
  end

  test "canonical item matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "product_id" => "prod_123",
      "connection_id" => Ecto.UUID.generate(),
      "source_system" => "stripe",
      "name" => "Premium Plan",
      "description" => "Our top-tier subscription",
      "sku" => "PLAN-PREM",
      "active" => true,
      "type" => "service",
      "unit_label" => "month",
      "unit_price" => "49.00",
      "is_sold" => true,
      "preferred_vendor_id" => "vendor-preferred",
      "class_id" => "class-services",
      "subsidiary_id" => "sub-main",
      "locations" => [
        %{
          "location_id" => "loc-main",
          "quantity_on_hand" => "12",
          "reorder_point" => "3"
        }
      ],
      "metadata" => %{"stripe_event_id" => "evt_prod1"}
    }

    # Validate payload through the embedded schema first
    {:ok, validated_payload} = ProductPayload.validate(payload_attrs)

    # Transform to canonical struct
    canonical = Item.from_payload(validated_payload)

    # Convert to map (this simulates what goes into the DB/JSON)
    map_for_export = Item.to_map(canonical)

    assert map_for_export["product_id"] == validated_payload.source_id
    assert map_for_export["connection_id"] == payload_attrs["connection_id"]
    assert map_for_export["preferred_vendor_id"] == "vendor-preferred"
    assert map_for_export["class_id"] == "class-services"
    assert map_for_export["subsidiary_id"] == "sub-main"
    assert map_for_export["locations"] == payload_attrs["locations"]
    refute Map.has_key?(map_for_export, "source_id")
    refute Map.has_key?(map_for_export, "id")

    # Validate against schema
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end

  test "catches schema violations (e.g. if we broke the struct)", %{schema: schema} do
    # Manually create a bad map that mimics a broken struct transformation
    bad_map = %{
      "product_id" => "prod_456",
      # "name" is missing (required)
      # Schema enum only allows "good" or "service"
      "type" => "invalid_type"
    }

    assert {:error, errors} = ExJsonSchema.Validator.validate(schema, bad_map)

    # Verify specific errors
    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "name")
           end)

    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Value is not allowed in enum")
           end)
  end
end
