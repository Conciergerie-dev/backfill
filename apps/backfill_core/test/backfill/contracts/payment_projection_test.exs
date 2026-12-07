# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.PaymentProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Payment
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.PaymentProjectionData
  alias Backfill.Contracts.Surface.PaymentProjections
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload

  test "projects canonical payment objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(PaymentProjections.api(), canonical_payment_map())

    assert Map.has_key?(projection, "source_id")
    assert Map.has_key?(projection, "connection_id")
    assert Map.has_key?(projection, "amount")
    assert Map.has_key?(projection, "currency")
    assert projection["payment_method_type"] == "credit_card"
    assert projection["payment_method_details"]["brand"] == "visa"
    assert Map.has_key?(projection, "allocations")
    refute Map.has_key?(projection, "unapplied_amount")
  end

  test "projects payment list fields into a flat map" do
    assert {:ok, row} =
             Projection.project_flat(PaymentProjections.list_view(), canonical_payment_map())

    assert row["payment_date"]
    assert row["payment_number"] == "pay_projection"
    assert row["customer"] == "cust_projection"
    assert row["payment_method_type"] == "credit_card"
    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("50.00"))
    assert row["status"] == "completed"
  end

  test "builds nested input schema from payment MCP projection" do
    schema = PaymentProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "amount" in schema["required"]
    assert "status" in schema["required"]
    refute "payment_id" in schema["required"]

    allocation_schema = get_in(schema, ["properties", "allocations", "items"])
    assert allocation_schema["type"] == "object"
    assert "invoice_id" in allocation_schema["required"]
    assert "amount" in allocation_schema["required"]
    refute Map.has_key?(schema["properties"], "unapplied_amount")
  end

  test "derives method type from legacy payment_method in resource projections" do
    projection = PaymentProjectionData.from_document(%{payment_method: "card"})

    assert projection["payment_method_type"] == "credit_card"
  end

  test "resource projections derive legacy invoice_id from allocations" do
    projection =
      PaymentProjectionData.from_document(%{},
        payload: %{
          "allocations" => [
            %{"invoice_id" => "inv_allocated", "amount" => "50.00"}
          ]
        }
      )

    assert projection["invoice_id"] == "inv_allocated"
  end

  defp canonical_payment_map do
    payload_attrs = %{
      "payment_id" => "pay_projection",
      "source_id" => "pay_projection",
      "connection_id" => "conn_projection",
      "source_system" => "stripe",
      "amount" => "50.00",
      "currency" => "USD",
      "status" => "completed",
      "customer_id" => "cust_projection",
      "invoice_id" => "inv_projection",
      "payment_method" => "card",
      "payment_method_details" => %{"type" => "card", "brand" => "visa"},
      "occurred_at" => ~U[2026-04-01 12:00:00Z],
      "allocations" => [
        %{
          "invoice_id" => "inv_projection",
          "amount" => "50.00",
          "allocated_at" => "2026-04-01T12:00:00Z"
        }
      ]
    }

    {:ok, validated_payload} = PaymentPayload.validate(payload_attrs)

    validated_payload
    |> Payment.from_payload()
    |> Payment.to_map()
  end
end
