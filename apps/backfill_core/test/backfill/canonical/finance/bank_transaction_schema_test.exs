# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.BankTransactionSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.SchemaArtifacts

  setup do
    schema =
      :bank_transaction
      |> SchemaArtifacts.read!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated bank transaction schema artifact is up to date" do
    refute SchemaArtifacts.drift?(:bank_transaction)
  end

  test "bank transaction schema accepts representative payload", %{schema: schema} do
    payload = %{
      "transaction_id" => "txn_123",
      "bank_account_id" => "bank_acc_123",
      "amount" => "82.19",
      "currency" => "USD",
      "posted_at" => "2026-04-17T09:45:00Z",
      "description" => "Office Depot",
      "merchant_name" => "Office Depot",
      "category" => "Office Supplies",
      "transaction_type" => "expense",
      "status" => "posted",
      "expense_account_id" => "acct_exp_123",
      "expense_account_code" => "6100",
      "customer_id" => "cust_123",
      "check_number" => "1042",
      "reference_number" => "ACH-55",
      "running_balance" => "918.31",
      "metadata" => %{"source" => "feed"}
    }

    assert :ok = ExJsonSchema.Validator.validate(schema, payload)
  end
end
