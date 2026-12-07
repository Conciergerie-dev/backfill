# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.BankAccountSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.SchemaArtifacts

  setup do
    schema =
      :bank_account
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated bank account schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:bank_account)
  end

  test "bank account schema accepts representative payload", %{schema: schema} do
    payload = %{
      "bank_account_id" => "bank_acc_123",
      "institution_name" => "First Test Bank",
      "name" => "Operating Checking",
      "mask" => "4321",
      "account_type" => "checking",
      "currency" => "USD",
      "gl_account_id" => "acct_123",
      "gl_account_code" => "1000",
      "current_balance" => "1250.50",
      "available_balance" => "1240.00",
      "balance_as_of" => "2026-04-17T12:00:00Z",
      "status" => "active",
      "last_import_at" => "2026-04-17T12:30:00Z",
      "last_transaction_date" => "2026-04-16",
      "metadata" => %{"provider" => "plaid"}
    }

    assert :ok = ExJsonSchema.Validator.validate(schema, payload)
  end
end
