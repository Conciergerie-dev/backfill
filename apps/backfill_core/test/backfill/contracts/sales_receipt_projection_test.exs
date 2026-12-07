# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.SalesReceiptProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.SalesReceipt
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.SalesReceiptProjectionMetadata
  alias Backfill.Contracts.Surface.SalesReceiptProjections
  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload

  test "projects canonical sales receipt objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(SalesReceiptProjections.api(), canonical_sales_receipt_map())

    assert Map.has_key?(projection, "source_id")
    assert Map.has_key?(projection, "connection_id")
    assert Map.has_key?(projection, "total_amount")
    assert Map.has_key?(projection, "subtotal")
    assert Map.has_key?(projection, "tax_amount")
    assert Map.has_key?(projection, "discount_amount")
    assert Map.has_key?(projection, "document_date")
    assert Map.has_key?(projection, "effective_date")
    assert Map.has_key?(projection, "receipt_date")
    assert Map.has_key?(projection, "sales_rep_id")
    assert Map.has_key?(projection, "ship_method")
    assert Map.has_key?(projection, "revenue_account_id")
    assert Map.has_key?(projection, "lines")
    refute Map.has_key?(projection, "totals")

    assert [line] = projection["lines"]
    assert line["line_number"] == 1
    assert line["line_type"] == "service"
    assert projection["subtotal"] == "95.00"
    assert projection["tax_amount"] == "0"
    assert projection["discount_amount"] == "0"
    assert projection["approval_status"] == "approved"
    assert projection["document_date"] == "2026-04-01"
    assert projection["effective_date"] == "2026-04-02"
    assert projection["sales_rep_id"] == "rep_123"
    assert projection["ship_method"] == "ground"
    assert projection["revenue_account_id"] == "revenue-account-123"
  end

  test "projects sales receipt workflow and accounting dates into list fields" do
    assert {:ok, row} =
             Projection.project_flat(
               SalesReceiptProjections.list_view(),
               canonical_sales_receipt_map()
             )

    assert row["status"] == "closed"
    assert row["approval_status"] == "approved"
    assert row["document_date"] == "2026-04-01"
    assert row["effective_date"] == "2026-04-02"
  end

  test "projects sales receipt list fields into a flat map" do
    row =
      canonical_sales_receipt_map()
      |> Map.merge(%{
        "customer_name" => "Projection Customer",
        "description" => "Projected description",
        "category" => "services",
        "approval_status" => "approved"
      })
      |> SalesReceiptProjectionMetadata.serialize_row()

    assert row["receipt_date"] == "2026-04-01"
    assert row["customer_name"] == "Projection Customer"
    assert row["description"] == "Projected description"
    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("95.00"))
    assert row["approval_status"] == "approved"
  end

  test "defaults canonical amount to total_amount without shadowing list amount" do
    canonical = canonical_sales_receipt_map()

    assert canonical["amount"] == "95.00"

    row = SalesReceiptProjectionMetadata.serialize_row(canonical)

    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("95.00"))
  end

  test "builds nested input schema from sales receipt MCP projection" do
    schema = SalesReceiptProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "total_amount" in schema["required"]
    refute "receipt_id" in schema["required"]
    refute "status" in schema["required"]
    refute Map.has_key?(schema["properties"], "totals")

    line_item_schema = get_in(schema, ["properties", "line_items", "items"])
    assert line_item_schema["type"] == "object"
    assert Map.has_key?(line_item_schema["properties"], "line_type")
    assert Map.has_key?(line_item_schema["properties"], "unit_amount")
    assert Map.has_key?(schema["properties"], "sales_rep_id")
    assert Map.has_key?(schema["properties"], "ship_method")
    assert Map.has_key?(schema["properties"], "revenue_account_id")
  end

  defp canonical_sales_receipt_map do
    payload_attrs = %{
      "receipt_id" => "sr_projection",
      "source_id" => "sr_projection",
      "connection_id" => "conn_projection",
      "source_system" => "stripe",
      "document_number" => "SR-001",
      "customer_id" => "cust_projection",
      "status" => "closed",
      "approval_status" => "approved",
      "currency" => "USD",
      "total_amount" => "95.00",
      "document_date" => ~D[2026-04-01],
      "effective_date" => ~D[2026-04-02],
      "receipt_date" => ~D[2026-04-01],
      "sales_rep_id" => "rep_123",
      "ship_method" => "ground",
      "revenue_account_id" => "revenue-account-123",
      "line_items" => [
        %{
          "line_type" => "service",
          "description" => "Consulting",
          "amount" => "95.00",
          "quantity" => "1",
          "unit_amount" => "95.00"
        }
      ]
    }

    {:ok, validated_payload} = SalesReceiptPayload.validate(payload_attrs)

    validated_payload
    |> SalesReceipt.from_payload()
    |> SalesReceipt.to_map()
  end
end
