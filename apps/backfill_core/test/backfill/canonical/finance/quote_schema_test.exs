# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.QuoteSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Quote
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Quote, as: QuotePayload

  setup do
    schema =
      :quote
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated quote schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:quote)
  end

  test "canonical quote matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "quote_id" => "q_123",
      "connection_id" => "conn_123",
      "source_system" => "salesforce",
      "document_number" => "Q-001",
      "customer_id" => "cust_123",
      "status" => "draft",
      "approval_status" => "pending_approval",
      "memo" => "Quote customer note",
      "currency" => "USD",
      "total_amount" => "1500.00",
      "issued_at" => DateTime.utc_now(),
      "expires_at" => DateTime.utc_now(),
      "lines" => [
        %{
          "description" => "Quoted services",
          "amount" => "1500.00",
          "class_id" => "class-pre-sales",
          "location_id" => "loc-enterprise",
          "dimensions" => %{"class" => "Pre-sales", "location" => "Enterprise"}
        }
      ]
    }

    {:ok, validated_payload} = QuotePayload.validate(payload_attrs)
    canonical = Quote.from_payload(validated_payload)
    map_for_export = Quote.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "q_123"
    assert canonical.approval_status == "pending_approval"
    assert map_for_export["approval_status"] == "pending_approval"
    assert canonical.memo == "Quote customer note"
    assert map_for_export["memo"] == "Quote customer note"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-pre-sales"
    assert line["location_id"] == "loc-enterprise"
    assert line["dimensions"] == %{"class" => "Pre-sales", "location" => "Enterprise"}
  end
end
