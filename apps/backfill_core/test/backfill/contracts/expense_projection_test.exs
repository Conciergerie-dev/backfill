# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.ExpenseProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Expense
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.ExpenseProjectionData
  alias Backfill.Contracts.Surface.ExpenseProjectionMetadata
  alias Backfill.Contracts.Surface.ExpenseProjections
  alias Backfill.Inbound.Payloads.Expense, as: ExpensePayload

  test "projects canonical expense objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(ExpenseProjections.api(), canonical_expense_map())

    assert Map.has_key?(projection, "source_id")
    assert Map.has_key?(projection, "connection_id")
    assert Map.has_key?(projection, "document_date")
    assert Map.has_key?(projection, "effective_date")
    assert Map.has_key?(projection, "expense_date")
    assert Map.has_key?(projection, "vendor_name")
    assert Map.has_key?(projection, "payment_account_id")
    assert projection["is_1099_eligible"] == true
    assert projection["form_1099_type"] == "1099-MISC"
    assert projection["payment_method_type"] == "credit_card"
    assert projection["payment_method_details"]["brand"] == "visa"
    assert Map.has_key?(projection, "line_items")

    assert [line] = projection["line_items"]
    assert line["line_number"] == 1
    assert line["line_type"] == "product"
  end

  test "projects expense list fields into a flat map" do
    row =
      canonical_expense_map()
      |> Map.merge(%{
        "merchant" => "Projection Vendor",
        "description" => "Projected description",
        "approval_status" => "approved",
        "payment_account" => "Checking",
        "inserted_at" => ~U[2026-04-01 12:00:00Z]
      })
      |> ExpenseProjectionMetadata.serialize_row()

    assert row["expense_date"] == "2026-04-01"
    assert row["merchant"] == "Projection Vendor"
    assert row["description"] == "Projected description"
    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("250.00"))
    assert row["approval_status"] == "approved"
    assert row["payment_account"] == "Checking"
    assert row["payment_method_type"] == "credit_card"
  end

  test "projects normalized accounting dates from resource fields" do
    projection =
      ExpenseProjectionData.from_document(%{
        source_id: "exp-source",
        amount: Decimal.new("250.00"),
        currency: "USD",
        approval_status: :approved,
        document_date: ~D[2026-04-02],
        effective_date: ~D[2026-04-03],
        expense_date: ~D[2026-04-01],
        vendor_name: "Acme Supplies",
        is_1099_eligible: true,
        form_1099_type: "1099-MISC",
        metadata: %{}
      })

    assert projection["approval_status"] == "approved"
    assert projection["document_date"] == ~D[2026-04-02]
    assert projection["effective_date"] == ~D[2026-04-03]
    assert projection["expense_date"] == ~D[2026-04-01]
    assert projection["is_1099_eligible"] == true
    assert projection["form_1099_type"] == "1099-MISC"
  end

  test "falls back from expense date when normalized dates are absent" do
    projection =
      ExpenseProjectionData.from_document(%{
        approval_status: :approved,
        expense_date: ~D[2026-04-01]
      })

    assert projection["document_date"] == ~D[2026-04-01]
    assert projection["effective_date"] == ~D[2026-04-01]
  end

  test "derives method type from legacy payment_method in resource projections" do
    projection = ExpenseProjectionData.from_document(%{payment_method: "Credit Card"})

    assert projection["payment_method_type"] == "credit_card"
  end

  test "builds nested input schema from expense MCP projection" do
    schema = ExpenseProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "amount" in schema["required"]
    refute "expense_id" in schema["required"]
    refute "status" in schema["required"]
    assert Map.has_key?(schema["properties"], "is_1099_eligible")
    assert Map.has_key?(schema["properties"], "form_1099_type")

    line_item_schema = get_in(schema, ["properties", "lines", "items"])
    assert line_item_schema["type"] == "object"
    assert Map.has_key?(line_item_schema["properties"], "line_type")
    assert Map.has_key?(line_item_schema["properties"], "expense_account_id")
  end

  defp canonical_expense_map do
    payload_attrs = %{
      "expense_id" => "exp_projection",
      "source_id" => "exp_projection",
      "connection_id" => "conn_projection",
      "source_system" => "stripe",
      "currency" => "USD",
      "amount" => "250.00",
      "approval_status" => "approved",
      "document_date" => ~D[2026-04-02],
      "effective_date" => ~D[2026-04-03],
      "expense_date" => ~D[2026-04-01],
      "status" => "approved",
      "vendor_name" => "Acme Supplies",
      "is_1099_eligible" => true,
      "form_1099_type" => "1099-MISC",
      "description" => "Office supplies",
      "payment_method" => "card",
      "payment_method_details" => %{"brand" => "visa", "last4" => "4242"},
      "line_items" => [
        %{
          "line_type" => "line_item",
          "description" => "Paper",
          "amount" => "250.00",
          "quantity" => "1"
        }
      ]
    }

    {:ok, validated_payload} = ExpensePayload.validate(payload_attrs)

    validated_payload
    |> Expense.from_payload()
    |> Expense.to_map()
  end
end
