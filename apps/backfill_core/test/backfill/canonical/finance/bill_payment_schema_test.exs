# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.BillPaymentSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.BillPayment
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.BillPayment, as: BillPaymentPayload

  setup do
    schema =
      :bill_payment
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated bill payment schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:bill_payment)
  end

  test "canonical bill payment matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "payment_id" => "pay_123",
      "payment_number" => "PAY-123",
      "vendor_id" => "vnd_123",
      "bill_id" => "bill_123",
      "amount" => "500.00",
      "currency" => "USD",
      "payment_date" => "2023-01-15",
      "payment_method" => "check",
      "payment_method_details" => %{"check_number" => "1001"},
      "memo" => "Payment remittance note",
      "approval_status" => "pending_approval",
      "is_1099_eligible" => true,
      "form_1099_type" => "1099-NEC",
      "status" => "completed"
    }

    {:ok, validated_payload} = BillPaymentPayload.validate(payload_attrs)
    canonical = BillPayment.from_payload(validated_payload)
    map_for_export = BillPayment.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert canonical.memo == "Payment remittance note"
    assert map_for_export["memo"] == "Payment remittance note"
    assert canonical.payment_number == "PAY-123"
    assert canonical.approval_status == "pending_approval"
    assert map_for_export["payment_number"] == "PAY-123"
    assert map_for_export["approval_status"] == "pending_approval"
    assert canonical.is_1099_eligible
    assert canonical.form_1099_type == "1099-NEC"
    assert map_for_export["is_1099_eligible"] == true
    assert map_for_export["form_1099_type"] == "1099-NEC"
    assert map_for_export["payment_method_type"] == "check"
    assert map_for_export["payment_method_details"]["check_number"] == "1001"
    assert get_in(map_for_export, ["allocations", Access.at(0), "bill_id"]) == "bill_123"
    assert get_in(map_for_export, ["allocations", Access.at(0), "allocated_on"]) == "2023-01-15"
  end

  test "multiple VendorBill allocations do not invent a conflicting header bill" do
    {:ok, validated_payload} =
      BillPaymentPayload.validate(%{
        "payment_id" => "multi-bill-payment",
        "vendor_id" => Ecto.UUID.generate(),
        "amount" => "100",
        "currency" => "USD",
        "allocations" => [
          %{
            "allocation_id" => "allocation-a",
            "bill_id" => Ecto.UUID.generate(),
            "amount" => "60"
          },
          %{
            "allocation_id" => "allocation-b",
            "bill_id" => Ecto.UUID.generate(),
            "amount" => "40"
          }
        ]
      })

    canonical = BillPayment.from_payload(validated_payload)

    assert canonical.bill_id == nil
    assert length(canonical.allocations) == 2
  end
end
