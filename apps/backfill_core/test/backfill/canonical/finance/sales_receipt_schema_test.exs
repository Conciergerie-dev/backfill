# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.SalesReceiptSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload

  setup do
    schema =
      :sales_receipt
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated sales receipt schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:sales_receipt)
  end

  test "canonical sales receipt matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "receipt_id" => "rcpt_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "document_number" => "SR-001",
      "customer_id" => "cust_123",
      "status" => "closed",
      "approval_status" => "approved",
      "currency" => "USD",
      "total_amount" => "50.00",
      "document_date" => "2026-04-01",
      "effective_date" => "2026-04-02",
      "receipt_date" => "2023-05-01",
      "sales_rep_id" => "rep_123",
      "ship_method" => "ground",
      "revenue_account_id" => "revenue-account-123",
      "line_items" => [
        %{
          "description" => "Software Consulting",
          "line_type" => "service",
          "amount" => "50.00",
          "quantity" => "1",
          "unit_amount" => "50.00",
          "class_id" => "class-sales",
          "location_id" => "loc-online",
          "dimensions" => %{"class" => "Sales", "location" => "Online"}
        }
      ]
    }

    {:ok, validated_payload} = SalesReceiptPayload.validate(payload_attrs)
    canonical = SalesReceipt.from_payload(validated_payload)
    map_for_export = SalesReceipt.to_map(canonical)

    assert canonical.approval_status == "approved"
    assert canonical.document_date == ~D[2026-04-01]
    assert canonical.effective_date == ~D[2026-04-02]
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["approval_status"] == "approved"
    assert map_for_export["document_date"] == "2026-04-01"
    assert map_for_export["effective_date"] == "2026-04-02"
    assert map_for_export["sales_rep_id"] == "rep_123"
    assert map_for_export["ship_method"] == "ground"
    assert map_for_export["revenue_account_id"] == "revenue-account-123"
    refute Map.has_key?(map_for_export, "line_items")
    assert get_in(map_for_export, ["lines", Access.at(0), "line_type"]) == "service"
    assert get_in(map_for_export, ["lines", Access.at(0), "class_id"]) == "class-sales"
    assert get_in(map_for_export, ["lines", Access.at(0), "location_id"]) == "loc-online"

    assert get_in(map_for_export, ["lines", Access.at(0), "dimensions"]) == %{
             "class" => "Sales",
             "location" => "Online"
           }

    assert map_for_export["subtotal"] == "50.00"
    assert map_for_export["tax_amount"] == "0"
    assert map_for_export["discount_amount"] == "0"
    refute Map.has_key?(map_for_export, "totals")
  end

  test "derives document and effective dates from receipt_date" do
    payload_attrs = %{
      "receipt_id" => "rcpt_dates_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "status" => "closed",
      "currency" => "USD",
      "total_amount" => "50.00",
      "receipt_date" => "2026-04-10"
    }

    {:ok, validated_payload} = SalesReceiptPayload.validate(payload_attrs)
    canonical = SalesReceipt.from_payload(validated_payload)
    map_for_export = SalesReceipt.to_map(canonical)

    assert canonical.document_date == ~D[2026-04-10]
    assert canonical.effective_date == ~D[2026-04-10]
    assert map_for_export["document_date"] == "2026-04-10"
    assert map_for_export["effective_date"] == "2026-04-10"
  end

  test "derives canonical totals from sales receipt line types" do
    payload_attrs = %{
      "receipt_id" => "rcpt_calc_123",
      "source_id" => "rcpt_calc_123",
      "connection_id" => "conn_123",
      "source_system" => "manual",
      "currency" => "USD",
      "total_amount" => "115.00",
      "line_items" => [
        %{
          "line_type" => "service",
          "description" => "Consulting",
          "amount" => "100.00"
        },
        %{
          "line_type" => "discount",
          "description" => "Discount",
          "amount" => "5.00"
        },
        %{
          "line_type" => "tax",
          "description" => "Sales tax",
          "amount" => "20.00"
        }
      ]
    }

    {:ok, validated_payload} = SalesReceiptPayload.validate(payload_attrs)
    canonical = SalesReceipt.from_payload(validated_payload)

    assert Decimal.equal?(canonical.subtotal, Decimal.new("100.00"))
    assert Decimal.equal?(canonical.discount_amount, Decimal.new("5.00"))
    assert Decimal.equal?(canonical.tax_amount, Decimal.new("20.00"))
    assert Decimal.equal?(canonical.total_amount, Decimal.new("115.00"))
  end
end
