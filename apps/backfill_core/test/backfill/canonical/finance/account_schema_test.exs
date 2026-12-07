# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.AccountSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.Account
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Account, as: AccountPayload

  setup do
    schema =
      :account
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated account schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:account)
  end

  test "canonical account matches JSON schema", %{schema: schema} do
    payload_attrs = %{
      "account_id" => "acc_123",
      "connection_id" => "conn_123",
      "name" => "Cash",
      "code" => "1000",
      "type" => "asset",
      "sub_type" => "bank",
      "slot" => "cash",
      "subsidiary_id" => "sub-main",
      "normal_balance" => "debit",
      "currency" => "USD",
      "active" => true
    }

    {:ok, validated_payload} = AccountPayload.validate(payload_attrs)
    canonical = Account.from_payload(validated_payload)
    map_for_export = Account.to_map(canonical)

    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["source_id"] == "acc_123"
    assert map_for_export["slot"] == "cash"
    assert map_for_export["subsidiary_id"] == "sub-main"
    assert map_for_export["normal_balance"] == "debit"
    assert map_for_export["currency"] == "USD"
  end
end
