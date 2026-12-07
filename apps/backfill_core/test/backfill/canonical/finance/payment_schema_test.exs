# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.PaymentSchemaTest do
  use ExUnit.Case, async: true
  alias Backfill.Canonical.Payment
  alias Backfill.Contracts.SchemaArtifacts
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload

  @schema_path Application.app_dir(:backfill_core, "priv/schemas/finance/payment/v1.json")

  setup do
    schema =
      @schema_path
      |> File.read!()
      |> Jason.decode!()
      |> ExJsonSchema.Schema.resolve()

    {:ok, schema: schema}
  end

  test "generated payment schema artifact is up to date" do
    artifact =
      @schema_path
      |> File.read!()
      |> Jason.decode!()

    assert artifact == SchemaArtifacts.schema!(:payment)
  end

  test "canonical payment matches JSON schema", %{schema: schema} do
    # Create a valid payload (similar to what comes from inbound)
    payload_attrs = %{
      "payment_id" => "pi_123",
      "source_id" => "pi_123",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "amount" => "50.00",
      "currency" => "USD",
      "status" => "completed",
      "customer_id" => "cus_abc",
      "invoice_id" => "inv_xyz",
      "payment_method" => "card",
      "payment_method_details" => %{"type" => "card", "brand" => "visa", "last4" => "4242"},
      "occurred_at" => DateTime.utc_now(),
      "metadata" => %{"stripe_event_id" => "evt_pay1"}
    }

    # Validate payload through the embedded schema first
    {:ok, validated_payload} = PaymentPayload.validate(payload_attrs)

    # Transform to canonical struct
    canonical = Payment.from_payload(validated_payload)

    # Convert to map (this simulates what goes into the DB/JSON)
    map_for_export = Payment.to_map(canonical)

    # Validate against schema
    assert :ok = ExJsonSchema.Validator.validate(schema, map_for_export)
    assert map_for_export["payment_method_type"] == "credit_card"
    assert map_for_export["payment_method_details"]["brand"] == "visa"
    assert map_for_export["invoice_id"] == "inv_xyz"
    assert get_in(map_for_export, ["allocations", Access.at(0), "invoice_id"]) == "inv_xyz"
    allocation_amount = get_in(map_for_export, ["allocations", Access.at(0), "amount"])
    assert Decimal.equal?(Decimal.new(allocation_amount), Decimal.new("50.00"))
    refute Map.has_key?(map_for_export, "unapplied_amount")
  end

  test "preserves a conflicting header reference for provenance validation" do
    payload_attrs = %{
      "payment_id" => "pi_alloc",
      "source_id" => "pi_alloc",
      "connection_id" => "conn_123",
      "source_system" => "stripe",
      "amount" => "75.00",
      "currency" => "USD",
      "status" => "completed",
      "invoice_id" => "legacy_invoice",
      "allocations" => [
        %{"invoice_id" => "inv_allocated", "amount" => "75.00"}
      ]
    }

    {:ok, validated_payload} = PaymentPayload.validate(payload_attrs)

    map_for_export =
      validated_payload
      |> Payment.from_payload()
      |> Payment.to_map()

    assert map_for_export["invoice_id"] == "legacy_invoice"
    assert get_in(map_for_export, ["allocations", Access.at(0), "invoice_id"]) == "inv_allocated"
  end

  test "catches schema violations (e.g. if we broke the struct)", %{schema: schema} do
    # Manually create a bad map that mimics a broken struct transformation
    bad_map = %{
      "source_id" => "pi_456",
      "amount" => 100,
      "currency" => 123
    }

    assert {:error, errors} = ExJsonSchema.Validator.validate(schema, bad_map)

    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "source_system")
           end)

    assert Enum.any?(errors, fn {msg, _path} ->
             String.contains?(msg, "Required") and String.contains?(msg, "status")
           end)

    assert Enum.any?(errors, fn {msg, path} ->
             String.contains?(msg, "Type mismatch. Expected String but got Integer") and
               error_path_matches?(path, "amount")
           end)

    assert Enum.any?(errors, fn {msg, path} ->
             String.contains?(msg, "Type mismatch. Expected String but got Integer") and
               error_path_matches?(path, "currency")
           end)
  end

  defp error_path_matches?(path, field) when is_binary(path), do: String.contains?(path, field)

  defp error_path_matches?(path, field) when is_list(path) do
    Enum.any?(path, &(to_string(&1) == field))
  end

  defp error_path_matches?(path, field), do: inspect(path) |> String.contains?(field)
end
