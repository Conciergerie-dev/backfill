# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.BillPaymentProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.BillPayment
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.BillPaymentProjectionData
  alias Backfill.Contracts.Surface.BillPaymentProjections
  alias Backfill.Inbound.Payloads.BillPayment, as: BillPaymentPayload

  test "projects canonical bill payment objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(BillPaymentProjections.api(), canonical_bill_payment_map())

    assert Map.has_key?(projection, "source_id")
    assert Map.has_key?(projection, "vendor_id")
    assert Map.has_key?(projection, "payment_date")
    assert projection["payment_number"] == "PAY-PROJECTION"
    assert projection["approval_status"] == "approved"
    assert projection["payment_method_type"] == "ach"
    assert projection["payment_method_details"]["network"] == "same_day"
    assert projection["is_1099_eligible"] == true
    assert projection["form_1099_type"] == "1099-NEC"
    assert Map.has_key?(projection, "allocations")
  end

  test "projects bill payment list fields into a flat map" do
    assert {:ok, row} =
             Projection.project_flat(
               BillPaymentProjections.list_view(),
               canonical_bill_payment_map()
             )

    assert row["payment_date"] == "2026-04-01"
    assert row["payment_id"] == "bp_projection"
    assert row["payment_number"] == "PAY-PROJECTION"
    assert row["vendor"] == "vendor_projection"
    assert row["bill_id"] == "bill_projection"
    assert row["payment_method_type"] == "ach"
    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("50.00"))
    assert row["status"] == "completed"
    assert row["approval_status"] == "approved"
  end

  test "builds nested input schema from bill payment MCP projection" do
    schema = BillPaymentProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "amount" in schema["required"]
    assert "vendor_id" in schema["required"]
    refute "payment_id" in schema["required"]
    refute "status" in schema["required"]
    assert Map.has_key?(schema["properties"], "is_1099_eligible")
    assert Map.has_key?(schema["properties"], "form_1099_type")
    assert Map.has_key?(schema["properties"], "payment_number")
    assert Map.has_key?(schema["properties"], "approval_status")

    allocations = schema["properties"]["allocations"]
    assert allocations["type"] == "array"
    assert allocations["items"]["type"] == "object"
    assert allocations["items"]["required"] == ["bill_id", "amount"]
    assert allocations["items"]["properties"]["operational_adjustments"]["type"] == "array"

    adjustment =
      allocations["items"]["properties"]["operational_adjustments"]["items"]

    assert "account_id" in adjustment["required"]
    refute Map.has_key?(adjustment["properties"], "account_code")
  end

  test "derives method type from legacy payment_method in resource projections" do
    projection = BillPaymentProjectionData.from_document(%{payment_method: "ach"})

    assert projection["payment_method_type"] == "ach"
  end

  test "projects persisted 1099 fields from bill payment resources" do
    projection =
      BillPaymentProjectionData.from_document(%{
        payment_number: "PAY-RESOURCE",
        approval_status: :pending_approval,
        is_1099_eligible: true,
        form_1099_type: "1099-NEC"
      })

    assert projection["payment_number"] == "PAY-RESOURCE"
    assert projection["approval_status"] == "pending_approval"
    assert projection["is_1099_eligible"] == true
    assert projection["form_1099_type"] == "1099-NEC"
  end

  defp canonical_bill_payment_map do
    payload_attrs = %{
      "payment_id" => "bp_projection",
      "payment_number" => "PAY-PROJECTION",
      "vendor_id" => "vendor_projection",
      "bill_id" => "bill_projection",
      "amount" => "50.00",
      "currency" => "USD",
      "payment_date" => ~D[2026-04-01],
      "payment_method" => "ach",
      "payment_method_details" => %{"network" => "same_day"},
      "approval_status" => "approved",
      "is_1099_eligible" => true,
      "form_1099_type" => "1099-NEC",
      "status" => "completed"
    }

    {:ok, validated_payload} = BillPaymentPayload.validate(payload_attrs)

    validated_payload
    |> BillPayment.from_payload()
    |> BillPayment.to_map()
  end
end
