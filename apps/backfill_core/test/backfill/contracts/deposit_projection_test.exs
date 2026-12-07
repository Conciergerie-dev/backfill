# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.DepositProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Deposit
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.DepositProjectionMetadata
  alias Backfill.Contracts.Surface.DepositProjections
  alias Backfill.Inbound.Payloads.Deposit, as: DepositPayload

  test "projects canonical deposit objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(DepositProjections.api(), canonical_deposit_map())

    assert Map.has_key?(projection, "source_id")
    assert Map.has_key?(projection, "document_number")
    assert Map.has_key?(projection, "deposit_date")
    assert Map.has_key?(projection, "line_items")

    assert [line_item] = projection["line_items"]
    assert line_item["line_number"] == 1
    assert line_item["source_document_type"] == "other"
    assert line_item["account_id"] == "acct_revenue"
  end

  test "projects deposit list fields into a flat map" do
    row =
      canonical_deposit_map()
      |> Map.merge(%{
        "line_count" => 2
      })
      |> DepositProjectionMetadata.serialize_row()

    assert row["deposit_date"] == "2026-04-01"
    assert row["document_number"] == "DEP-001"
    assert row["deposit_id"] == "dep_projection"
    assert row["deposit_to_account_id"] == "acct_projection"
    assert row["line_count"] == "2"
    assert Decimal.equal?(Decimal.new(row["total_amount"]), Decimal.new("150.00"))
    assert row["status"] == "deposited"
  end

  test "builds nested input schema from deposit MCP projection" do
    schema = DepositProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "total_amount" in schema["required"]
    refute "deposit_id" in schema["required"]
    refute "status" in schema["required"]

    line_item_schema = get_in(schema, ["properties", "lines", "items"])
    assert line_item_schema["type"] == "object"
    assert Map.has_key?(line_item_schema["properties"], "source_document_id")
    assert Map.has_key?(line_item_schema["properties"], "account_id")

    assert line_item_schema["properties"]["account_id"]["description"] ==
             "Line Posting Account ID"
  end

  defp canonical_deposit_map do
    payload_attrs = %{
      "deposit_id" => "dep_projection",
      "source_system" => "api",
      "document_number" => "DEP-001",
      "currency" => "USD",
      "total_amount" => "150.00",
      "deposit_date" => ~D[2026-04-01],
      "status" => "deposited",
      "deposit_to_account_id" => "acct_projection",
      "line_items" => [
        %{
          "line_number" => 1,
          "source_document_type" => "other",
          "source_document_id" => "other_projection",
          "description" => "Projection other funds",
          "amount" => "150.00",
          "account_id" => "acct_revenue"
        }
      ]
    }

    {:ok, validated_payload} = DepositPayload.validate(payload_attrs)

    validated_payload
    |> Deposit.from_payload()
    |> Deposit.to_map()
  end
end
