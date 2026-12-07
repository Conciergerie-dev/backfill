# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.CustomerSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.Customer
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Customer, as: CustomerPayload

  setup do
    schema =
      :customer
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated customer schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:customer)
  end

  test "canonical customer matches JSON schema", %{schema: schema} do
    # Create a valid payload (similar to what comes from inbound)
    payload_attrs = %{
      "customer_id" => "cus_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "name" => "Test Customer",
      "email" => "test@example.com",
      "phone" => "+15551234567",
      "currency" => "USD",
      "description" => "Enterprise customer",
      "credit_limit" => "25000.00",
      "sales_rep_id" => "rep_123",
      "price_level_id" => "pl_enterprise",
      "category_ids" => ["cat_enterprise", "cat_west"],
      "address" => %{
        "line1" => "123 Main St",
        "city" => "San Francisco",
        "state" => "CA",
        "postal_code" => "94105",
        "country" => "US"
      },
      "tax_ids" => [%{"type" => "vat", "value" => "GB123456789"}],
      "metadata" => %{"stripe_event_id" => "evt_cust1"}
    }

    # Validate payload through the embedded schema first
    {:ok, validated_payload} = CustomerPayload.validate(payload_attrs)

    # Transform to canonical struct
    canonical = Customer.from_payload(validated_payload)

    # Convert to map (this simulates what goes into the DB/JSON)
    map_for_export = Customer.to_map(canonical)

    # Validate against schema
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "cus_123"
    assert map_for_export["description"] == "Enterprise customer"
    assert map_for_export["credit_limit"] == "25000.00"
    assert map_for_export["sales_rep_id"] == "rep_123"
    assert map_for_export["price_level_id"] == "pl_enterprise"
    assert map_for_export["category_ids"] == ["cat_enterprise", "cat_west"]
  end

  test "catches schema violations (e.g. if we broke the struct)", %{schema: schema} do
    # Manually create a bad map that mimics a broken struct transformation
    bad_map = %{
      "source_id" => "cus_456",
      # "name" is missing (required)
      "email" => "invalid-email"
    }

    assert {:error, errors} = ExJsonSchema.Validator.validate(schema, bad_map)

    # Verify specific errors
    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "name")
           end)
  end
end
