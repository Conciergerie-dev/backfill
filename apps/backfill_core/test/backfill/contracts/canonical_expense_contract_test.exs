# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalExpenseContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Expense
  alias Backfill.Contracts.Canonical.Expense, as: CanonicalExpenseContract
  alias Backfill.Inbound.Payloads.Expense, as: ExpensePayload

  describe "json_schema/0" do
    test "emits workflow and normalized date fields" do
      schema = CanonicalExpenseContract.json_schema()

      assert schema["type"] == "object"
      assert "source_id" in schema["required"]
      assert "amount" in schema["required"]
      assert "currency" in schema["required"]
      assert Map.has_key?(schema["properties"], "approval_status")
      assert Map.has_key?(schema["properties"], "document_date")
      assert Map.has_key?(schema["properties"], "effective_date")
      assert Map.has_key?(schema["properties"], "is_1099_eligible")
      assert Map.has_key?(schema["properties"], "form_1099_type")
    end
  end

  describe "canonical conformance" do
    test "Backfill.Canonical.Expense.to_map/1 conforms to the canonical expense contract" do
      payload_attrs = %{
        "expense_id" => "exp_123",
        "source_system" => "api",
        "currency" => "USD",
        "amount" => "250.00",
        "approval_status" => "approved",
        "document_date" => "2026-04-02",
        "effective_date" => "2026-04-03",
        "expense_date" => "2026-04-01",
        "status" => "approved",
        "vendor_name" => "Acme Supplies",
        "is_1099_eligible" => true,
        "form_1099_type" => "1099-MISC",
        "description" => "Office supplies",
        "line_items" => [
          %{
            "description" => "Paper",
            "line_type" => "line_item",
            "amount" => "250.00",
            "quantity" => "1"
          }
        ],
        "metadata" => %{"source" => "test"}
      }

      {:ok, validated_payload} = ExpensePayload.validate(payload_attrs)
      canonical = Expense.from_payload(validated_payload)
      map_for_export = Expense.to_map(canonical)

      assert map_for_export["approval_status"] == "approved"
      assert map_for_export["document_date"] == "2026-04-02"
      assert map_for_export["effective_date"] == "2026-04-03"
      assert map_for_export["is_1099_eligible"] == true
      assert map_for_export["form_1099_type"] == "1099-MISC"

      resolved_schema =
        CanonicalExpenseContract.json_schema()
        |> ExJsonSchema.Schema.resolve()

      assert :ok = ExJsonSchema.Validator.validate(resolved_schema, map_for_export)
    end
  end
end
