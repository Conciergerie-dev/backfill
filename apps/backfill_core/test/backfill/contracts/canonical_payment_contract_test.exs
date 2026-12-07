# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalPaymentContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Payment
  alias Backfill.Contracts.Canonical.Payment, as: CanonicalPaymentContract
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload

  describe "json_schema/0" do
    test "emits nested allocation schema" do
      schema = CanonicalPaymentContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      refute "connection_id" in schema["required"]
      assert "amount" in schema["required"]
      assert "status" in schema["required"]

      allocations = schema["properties"]["allocations"]
      assert allocations["type"] == "array"
      assert allocations["items"]["type"] == "object"
      assert "invoice_id" in allocations["items"]["required"]
      assert "amount" in allocations["items"]["required"]
      refute Map.has_key?(schema["properties"], "unapplied_amount")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.Payment.to_map/1 conforms to the canonical payment contract" do
      payload_attrs = %{
        "payment_id" => "pay_123",
        "source_id" => "pay_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "amount" => "50.00",
        "currency" => "USD",
        "status" => "completed",
        "customer_id" => "cus_abc",
        "invoice_id" => "inv_xyz",
        "payment_method" => "card",
        "payment_method_details" => %{"type" => "card", "brand" => "visa"},
        "occurred_at" => DateTime.utc_now(),
        "metadata" => %{"stripe_event_id" => "evt_pay1"}
      }

      {:ok, validated_payload} = PaymentPayload.validate(payload_attrs)
      canonical = Payment.from_payload(validated_payload)
      map_for_export = Payment.to_map(canonical)

      resolved_schema =
        CanonicalPaymentContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
      assert map_for_export["payment_method_type"] == "credit_card"
      assert map_for_export["payment_method_details"]["brand"] == "visa"
    end
  end
end
