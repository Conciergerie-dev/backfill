# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.BankTransferSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.BankTransfer
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.BankTransfer, as: BankTransferPayload

  setup do
    schema =
      :bank_transfer
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated bank transfer schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:bank_transfer)
  end

  test "canonical bank transfer matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "transfer_id" => "bt_123",
      "source_system" => "api",
      "transfer_number" => "TR-123",
      "amount" => "500.00",
      "currency" => "USD",
      "transfer_date" => "2026-04-15",
      "memo" => "Treasury sweep",
      "from_account_id" => "acct_from_123",
      "to_account_id" => "acct_to_123",
      "status" => "approved"
    }

    {:ok, validated_payload} = BankTransferPayload.validate(payload_attrs)
    canonical = BankTransfer.from_payload(validated_payload)
    map_for_export = BankTransfer.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "bt_123"
    assert map_for_export["from_account_id"] == "acct_from_123"
    assert map_for_export["to_account_id"] == "acct_to_123"
  end
end
