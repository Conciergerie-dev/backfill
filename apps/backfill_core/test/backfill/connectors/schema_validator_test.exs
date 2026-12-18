# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SchemaValidatorTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.SchemaValidator

  describe "validate/3" do
    test "validates a valid invoice canonical" do
      canonical = %{
        "schema_version" => "1.1",
        "invoice_id" => "inv_123",
        "source_id" => "inv_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "currency" => "USD",
        "total_amount" => "100.00",
        "customer_id" => "cus_123",
        "status" => "paid",
        "issued_at" => "2024-01-15T10:30:00Z",
        "due_at" => "2024-02-15T10:30:00Z",
        "metadata" => %{},
        "lines" => [
          %{
            "amount" => "100.00",
            "description" => "Service fee"
          }
        ]
      }

      assert :ok = SchemaValidator.validate(:invoice, canonical)
    end

    test "returns errors for invalid invoice - missing lines" do
      canonical = %{
        "invoice_id" => "inv_123",
        "currency" => "USD",
        "total_amount" => "100.00"
        # Missing required "lines" field
      }

      assert {:error, errors} = SchemaValidator.validate(:invoice, canonical)
      assert length(errors) > 0
      assert Enum.any?(errors, fn e -> String.contains?(inspect(e), "lines") end)
    end

    test "validates a valid payment canonical" do
      canonical = %{
        "schema_version" => "1.1",
        "payment_id" => "pay_123",
        "source_id" => "pay_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "amount" => "50.00",
        "currency" => "USD",
        "status" => "completed",
        "customer_id" => "cus_123",
        "occurred_at" => "2024-01-15T10:30:00Z",
        "metadata" => %{}
      }

      assert :ok = SchemaValidator.validate(:payment, canonical)
    end

    test "returns errors for invalid payment - bad currency format" do
      canonical = %{
        "payment_id" => "pay_123",
        "amount" => "50.00",
        # Too short
        "currency" => "US",
        "status" => "completed"
      }

      assert {:error, errors} = SchemaValidator.validate(:payment, canonical)
      assert length(errors) > 0
    end

    test "skips validation in skip mode" do
      invalid_canonical = %{}

      assert :ok = SchemaValidator.validate(:invoice, invalid_canonical, mode: :skip)
    end

    test "logs warning but returns ok in warn mode" do
      invalid_canonical = %{
        "invoice_id" => "inv_123",
        "currency" => "USD",
        "total_amount" => "100.00"
        # Missing lines
      }

      assert :ok = SchemaValidator.validate(:invoice, invalid_canonical, mode: :warn)
    end

    test "returns error for non-existent schema type" do
      canonical = %{"id" => "123"}

      assert {:error, {:schema_not_found, :nonexistent_type}} =
               SchemaValidator.validate(:nonexistent_type, canonical)
    end
  end

  describe "validate!/3" do
    test "returns ok for valid document" do
      canonical = %{
        "payment_id" => "pay_123",
        "source_id" => "pay_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "amount" => "50.00",
        "currency" => "USD",
        "status" => "completed"
      }

      assert :ok = SchemaValidator.validate!(:payment, canonical)
    end

    test "raises for invalid document" do
      invalid_canonical = %{}

      assert_raise RuntimeError, ~r/Schema validation failed/, fn ->
        SchemaValidator.validate!(:invoice, invalid_canonical)
      end
    end
  end

  describe "schema_exists?/1" do
    test "returns true for existing schema" do
      assert SchemaValidator.schema_exists?(:invoice)
      assert SchemaValidator.schema_exists?(:payment)
      assert SchemaValidator.schema_exists?(:customer)
    end

    test "returns false for non-existing schema" do
      refute SchemaValidator.schema_exists?(:nonexistent)
    end
  end

  describe "available_schemas/0" do
    test "returns list of available schema types" do
      schemas = SchemaValidator.available_schemas()

      assert is_list(schemas)
      assert :invoice in schemas
      assert :payment in schemas
      assert :customer in schemas
    end

    test "returns every schema present under priv/schemas/finance/*/v1.json" do
      disk_names =
        Application.app_dir(:backfill_core, "priv/schemas/finance")
        |> Path.join("*/v1.json")
        |> Path.wildcard()
        |> Enum.map(&(&1 |> Path.dirname() |> Path.basename()))
        |> Enum.sort()

      schemas = SchemaValidator.available_schemas()

      actual_names =
        schemas
        |> Enum.map(&Atom.to_string/1)
        |> Enum.sort()

      assert actual_names == disk_names

      for extra <- [
            :adjustment,
            :contribution,
            :payout_reversal,
            :reserve_transaction,
            :stripe_fee,
            :topup
          ] do
        assert extra in schemas
      end
    end
  end

  describe "schema caching" do
    test "caches schema after first load" do
      # First call loads and caches
      canonical = %{
        "payment_id" => "pay_123",
        "source_id" => "pay_123",
        "connection_id" => "conn_123",
        "source_system" => "stripe",
        "amount" => "50.00",
        "currency" => "USD",
        "status" => "completed"
      }

      assert :ok = SchemaValidator.validate(:payment, canonical)

      # Second call should use cache
      assert :ok = SchemaValidator.validate(:payment, canonical)
    end
  end
end
