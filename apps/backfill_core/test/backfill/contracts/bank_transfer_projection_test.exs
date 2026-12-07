# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.BankTransferProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.BankTransfer
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.BankTransferProjectionMetadata
  alias Backfill.Contracts.Surface.BankTransferProjections
  alias Backfill.Inbound.Payloads.BankTransfer, as: BankTransferPayload

  test "projects canonical bank transfer objects with nested snake_case fields" do
    assert {:ok, projection} =
             Projection.project(BankTransferProjections.api(), canonical_bank_transfer_map())

    assert projection["source_id"] == "bt_projection"
    assert projection["transfer_number"] == "TR-001"
    assert projection["transfer_date"] == "2026-04-10"
    assert projection["from_account_id"] == "acct_from_projection"
    assert projection["to_account_id"] == "acct_to_projection"
    assert projection["status"] == "approved"
  end

  test "projects bank transfer list fields into a flat map" do
    row =
      canonical_bank_transfer_map()
      |> BankTransferProjectionMetadata.serialize_row()

    assert row["transfer_date"] == "2026-04-10"
    assert row["transfer_number"] == "TR-001"
    assert row["transfer_id"] == "bt_projection"
    assert row["from_account_id"] == "acct_from_projection"
    assert row["to_account_id"] == "acct_to_projection"
    assert Decimal.equal?(Decimal.new(row["amount"]), Decimal.new("125.00"))
    assert row["status"] == "approved"
  end

  test "builds nested input schema from bank transfer MCP projection" do
    schema = BankTransferProjections.create_input_schema()

    assert schema["type"] == "object"
    assert "amount" in schema["required"]
    assert "from_account_id" in schema["required"]
    assert "to_account_id" in schema["required"]
    refute "transfer_id" in schema["required"]
    refute "status" in schema["required"]
  end

  defp canonical_bank_transfer_map do
    payload_attrs = %{
      "transfer_id" => "bt_projection",
      "source_system" => "api",
      "transfer_number" => "TR-001",
      "amount" => "125.00",
      "currency" => "USD",
      "transfer_date" => ~D[2026-04-10],
      "memo" => "Projection transfer",
      "from_account_id" => "acct_from_projection",
      "to_account_id" => "acct_to_projection",
      "status" => "approved"
    }

    {:ok, validated_payload} = BankTransferPayload.validate(payload_attrs)

    validated_payload
    |> BankTransfer.from_payload()
    |> BankTransfer.to_map()
  end
end
