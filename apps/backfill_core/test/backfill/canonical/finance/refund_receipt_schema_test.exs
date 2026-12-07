# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.RefundReceiptSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.RefundReceipt
  alias Backfill.Inbound.Payloads.RefundReceipt, as: RefundReceiptPayload

  @schema_path Application.app_dir(:backfill_core, "priv/schemas/finance/refund_receipt/v1.json")

  setup do
    schema =
      @schema_path
      |> File.read!()
      |> Jason.decode!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "canonical refund receipt matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "refund_id" => "ref_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "document_number" => "RR-001",
      "customer_id" => "cust_123",
      "deposit_to_account_id" => "1d5ccbc1-e75e-47ea-96cf-9a4e84a92311",
      "status" => "processed",
      "memo" => "Refund customer note",
      "currency" => "USD",
      "total_amount" => "20.00",
      "net_amount" => "20.00",
      "document_date" => "2023-06-02",
      "effective_date" => "2023-06-03",
      "refund_date" => ~U[2023-06-01 00:00:00Z],
      "line_items" => [
        %{
          "description" => "Refunded service",
          "amount" => "20.00",
          "class_id" => "class-support",
          "location_id" => "loc-remote",
          "dimensions" => %{"class" => "Support", "location" => "Remote"}
        }
      ]
    }

    {:ok, validated_payload} = RefundReceiptPayload.validate(payload_attrs)
    canonical = RefundReceipt.from_payload(validated_payload)
    map_for_export = RefundReceipt.to_map(canonical)

    assert canonical.memo == "Refund customer note"
    assert canonical.deposit_to_account_id == "1d5ccbc1-e75e-47ea-96cf-9a4e84a92311"
    assert canonical.document_date == ~D[2023-06-02]
    assert canonical.effective_date == ~D[2023-06-03]
    assert map_for_export["memo"] == "Refund customer note"

    assert map_for_export["deposit_to_account_id"] ==
             "1d5ccbc1-e75e-47ea-96cf-9a4e84a92311"

    assert map_for_export["net_amount"] == "20.00"
    assert map_for_export["document_date"] == "2023-06-02"
    assert map_for_export["effective_date"] == "2023-06-03"
    assert [line] = map_for_export["lines"]
    assert line["class_id"] == "class-support"
    assert line["location_id"] == "loc-remote"
    assert line["dimensions"] == %{"class" => "Support", "location" => "Remote"}
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
  end
end
