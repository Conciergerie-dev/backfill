# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.JournalEntrySchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.JournalEntry
  alias Backfill.Contracts.Canonical.JournalEntry, as: JournalEntryContract
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.JournalEntry, as: JournalEntryPayload

  setup do
    schema =
      :journal_entry
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated journal entry schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:journal_entry)
  end

  test "contract requires account_id on lines and treats account_code as optional snapshot data" do
    line_schema = get_in(JournalEntryContract.json_schema(), ["properties", "lines", "items"])

    assert "account_id" in line_schema["required"]
    refute "account_code" in line_schema["required"]
  end

  test "canonical journal entry matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "entry_number" => "JE-123",
      "entry_date" => "2026-04-15",
      "document_date" => "2026-04-14",
      "effective_date" => "2026-04-15",
      "source_system" => "api",
      "status" => "draft",
      "approval_status" => "draft",
      "memo" => "Month-end accrual",
      "lines" => [
        %{
          "line_ref" => "line-1",
          "account_id" => "3d32a0ee-5af0-4f70-8d16-d478d5cb5b7d",
          "debit_amount" => "100.00",
          "description" => "Debit side",
          "class_id" => "9e37f6fd-a0f7-4f2f-8078-e9ec8b2ca805",
          "dimensions" => %{"department" => "ops"}
        },
        %{
          "line_ref" => "line-2",
          "account_id" => "8e06977b-1928-49e9-8157-d0d2c2d2c4e9",
          "credit_amount" => "100.00",
          "description" => "Credit side",
          "location_id" => "3417c880-dc4a-469f-a460-7e6676584111"
        }
      ]
    }

    {:ok, validated_payload} = JournalEntryPayload.validate(payload_attrs)
    canonical = JournalEntry.from_payload(validated_payload)
    map_for_export = JournalEntry.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert get_in(map_for_export, ["lines", Access.at(0), "account_id"])
    assert get_in(map_for_export, ["lines", Access.at(0), "debit_amount"]) == "100.00"
  end
end
