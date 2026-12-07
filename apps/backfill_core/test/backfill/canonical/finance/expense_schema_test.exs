# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.ExpenseSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Expense
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Expense, as: ExpensePayload

  setup do
    schema =
      :expense
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated expense schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:expense)
  end

  test "canonical expense matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "expense_id" => "exp_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "currency" => "USD",
      "amount" => "250.00",
      "approval_status" => "pending_approval",
      "document_date" => "2026-04-02",
      "effective_date" => "2026-04-03",
      "expense_date" => "2026-04-01",
      "status" => "approved",
      "vendor_name" => "Acme Supplies",
      "is_1099_eligible" => true,
      "form_1099_type" => "1099-MISC",
      "description" => "Office supplies",
      "memo" => "Expense approver note",
      "payment_method" => "Credit Card",
      "payment_method_details" => %{"brand" => "amex", "last4" => "0005"},
      "line_items" => [
        %{
          "description" => "Paper",
          "line_type" => "line_item",
          "amount" => "250.00",
          "quantity" => "1",
          "class_id" => "class-admin",
          "location_id" => "loc-office",
          "dimensions" => %{"class" => "Admin", "location" => "Office"}
        }
      ]
    }

    {:ok, validated_payload} = ExpensePayload.validate(payload_attrs)
    canonical = Expense.from_payload(validated_payload)
    map_for_export = Expense.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert [line] = map_for_export["lines"]
    assert line["line_type"] == "product"
    assert line["detail"]["type"] == "item"
    assert line["class_id"] == "class-admin"
    assert line["location_id"] == "loc-office"
    assert line["dimensions"] == %{"class" => "Admin", "location" => "Office"}
    assert canonical.approval_status == "pending_approval"
    assert canonical.document_date == ~D[2026-04-02]
    assert canonical.effective_date == ~D[2026-04-03]
    assert map_for_export["approval_status"] == "pending_approval"
    assert map_for_export["document_date"] == "2026-04-02"
    assert map_for_export["effective_date"] == "2026-04-03"
    assert canonical.memo == "Expense approver note"
    assert map_for_export["memo"] == "Expense approver note"
    assert canonical.is_1099_eligible
    assert canonical.form_1099_type == "1099-MISC"
    assert map_for_export["is_1099_eligible"] == true
    assert map_for_export["form_1099_type"] == "1099-MISC"
    assert map_for_export["payment_method_type"] == "credit_card"
    assert map_for_export["payment_method_details"]["last4"] == "0005"
    assert Decimal.equal?(Decimal.new(map_for_export["amount"]), Decimal.new("250.00"))
  end
end
