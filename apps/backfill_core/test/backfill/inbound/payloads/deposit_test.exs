# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.DepositTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.Payloads.Deposit

  describe "validate/1" do
    test "succeeds with all required fields" do
      params = %{
        "deposit_id" => "dep_001",
        "currency" => "USD",
        "total_amount" => "500.00"
      }

      assert {:ok, validated} = Deposit.validate(params)
      assert validated.deposit_id == "dep_001"
      assert validated.currency == "USD"
      assert validated.total_amount == "500.00"
    end

    test "succeeds with all fields populated" do
      params = %{
        "deposit_id" => "dep_002",
        "connection_id" => "conn_123",
        "source_system" => "quickbooks",
        "document_number" => "DEP-001",
        "status" => "deposited",
        "currency" => "USD",
        "total_amount" => "1000.00",
        "deposit_date" => "2025-01-15",
        "memo" => "Weekly deposit",
        "deposit_to_account_id" => "acct_checking",
        "cashback_amount" => "50.00",
        "cashback_account_id" => "acct_petty_cash",
        "cashback_memo" => "Petty cash",
        "line_items" => [
          %{"amount" => "500.00", "description" => "Payment 1"},
          %{"amount" => "500.00", "description" => "Payment 2"}
        ],
        "metadata" => %{"batch" => "weekly"}
      }

      assert {:ok, validated} = Deposit.validate(params)
      assert validated.deposit_id == "dep_002"
      assert validated.memo == "Weekly deposit"
      assert length(validated.line_items) == 2
    end

    test "defaults source_id from deposit_id" do
      params = %{
        "deposit_id" => "dep_auto_source",
        "currency" => "USD",
        "total_amount" => "100.00"
      }

      assert {:ok, validated} = Deposit.validate(params)
      assert validated.source_id == "dep_auto_source"
    end

    test "preserves explicit source_id over deposit_id" do
      params = %{
        "deposit_id" => "dep_003",
        "source_id" => "custom_source",
        "currency" => "USD",
        "total_amount" => "100.00"
      }

      assert {:ok, validated} = Deposit.validate(params)
      assert validated.source_id == "custom_source"
    end

    test "fails when deposit_id is missing" do
      params = %{"currency" => "USD", "total_amount" => "100.00"}

      assert {:error, {:invalid_payload, errors}} = Deposit.validate(params)
      assert Map.has_key?(errors, :deposit_id)
    end

    test "fails when currency is missing" do
      params = %{"deposit_id" => "dep_004", "total_amount" => "100.00"}

      assert {:error, {:invalid_payload, errors}} = Deposit.validate(params)
      assert Map.has_key?(errors, :currency)
    end

    test "fails when total_amount is missing" do
      params = %{"deposit_id" => "dep_005", "currency" => "USD"}

      assert {:error, {:invalid_payload, errors}} = Deposit.validate(params)
      assert Map.has_key?(errors, :total_amount)
    end

    test "fails for non-map input" do
      assert {:error, {:invalid_payload, _}} = Deposit.validate("not a map")
      assert {:error, {:invalid_payload, _}} = Deposit.validate(nil)
    end

    test "defaults line_items to empty list" do
      params = %{
        "deposit_id" => "dep_006",
        "currency" => "USD",
        "total_amount" => "100.00"
      }

      assert {:ok, validated} = Deposit.validate(params)
      assert validated.line_items == []
    end
  end
end
