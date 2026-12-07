# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.DepositSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Deposit
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Deposit, as: DepositPayload

  setup do
    schema =
      :deposit
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated deposit schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:deposit)
  end

  test "canonical deposit matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "deposit_id" => "dep_123",
      "source_system" => "api",
      "document_number" => "DEP-123",
      "currency" => "USD",
      "total_amount" => "500.00",
      "deposit_date" => "2026-04-15",
      "status" => "deposited",
      "deposit_to_account_id" => "acct_123",
      "line_items" => [
        %{
          "line_key" => "a39ae4f2-a91a-48a8-9c4f-03503093184d",
          "amount" => "500.00",
          "description" => "Customer payment",
          "source_document_type" => "other",
          "source_document_id" => "other_123",
          "account_id" => "acct_income"
        }
      ]
    }

    {:ok, validated_payload} = DepositPayload.validate(payload_attrs)
    canonical = Deposit.from_payload(validated_payload)
    map_for_export = Deposit.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)

    assert get_in(map_for_export, ["lines", Access.at(0), "source_document_id"]) ==
             "other_123"

    assert get_in(map_for_export, ["lines", Access.at(0), "account_id"]) == "acct_income"
    assert get_in(map_for_export, ["lines", Access.at(0), "amount"]) == "500.00"

    assert get_in(map_for_export, ["lines", Access.at(0), "line_key"]) ==
             "a39ae4f2-a91a-48a8-9c4f-03503093184d"
  end
end
