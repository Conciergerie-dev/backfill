# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.PaymentTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Payment, as: CanonicalPayment
  alias Backfill.Inbound.Payloads.Payment, as: PaymentPayload

  describe "validate/1" do
    test "rejects payloads without connection_id" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{})
               |> Map.delete("connection_id")
               |> PaymentPayload.validate()

      assert Map.fetch!(errors, :connection_id) == ["can't be blank"]
    end

    test "rejects invalid status with accepted values" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{"status" => "not_a_status"})
               |> PaymentPayload.validate()

      assert Map.fetch!(errors, :status) == [
               "must be one of: pending, completed, failed, refunded, void"
             ]
    end

    test "accepts valid allocations" do
      assert {:ok, payload} =
               valid_payload(%{
                 "allocations" => [
                   %{"invoice_id" => "inv_123", "amount" => "10.00"},
                   %{"invoice_id" => "inv_456", "amount" => Decimal.new("5.50")}
                 ]
               })
               |> PaymentPayload.validate()

      assert length(payload.allocations) == 2
    end

    test "rejects allocations without invoice_id" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{
                 "allocations" => [%{"amount" => "10.00"}]
               })
               |> PaymentPayload.validate()

      assert Map.fetch!(errors, :allocations) == [
               "must be a list of allocations with invoice_id and amount"
             ]
    end

    test "rejects allocations with non-decimal amounts" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{
                 "allocations" => [%{"invoice_id" => "inv_123", "amount" => "abc"}]
               })
               |> PaymentPayload.validate()

      assert Map.fetch!(errors, :allocations) == [
               "must be a list of allocations with invoice_id and amount"
             ]
    end

    test "rejects allocations when the payload is not a list" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{
                 "allocations" => %{"invoice_id" => "inv_123", "amount" => "10.00"}
               })
               |> PaymentPayload.validate()

      assert "must be a list of allocations with invoice_id and amount" in Map.fetch!(
               errors,
               :allocations
             )
    end

    test "rejects mixed valid and invalid allocations" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{
                 "allocations" => [
                   %{"invoice_id" => "inv_123", "amount" => "10.00"},
                   %{"invoice_id" => "", "amount" => "5.00"}
                 ]
               })
               |> PaymentPayload.validate()

      assert Map.fetch!(errors, :allocations) == [
               "must be a list of allocations with invoice_id and amount"
             ]
    end
  end

  describe "canonical mapping" do
    test "defaults source_system and accepts legacy deposit_account_id" do
      assert {:ok, payload} =
               valid_payload(%{
                 "deposit_account_id" => "acct_legacy"
               })
               |> PaymentPayload.validate()

      canonical = CanonicalPayment.from_payload(payload)

      assert canonical.source_system == "api"
      assert canonical.deposit_to_account_id == "acct_legacy"
    end

    test "derives payment_method_type and preserves details" do
      assert {:ok, payload} =
               valid_payload(%{
                 "payment_method" => "card",
                 "payment_method_details" => %{"type" => "card", "last4" => "4242"}
               })
               |> PaymentPayload.validate()

      canonical = CanonicalPayment.from_payload(payload)

      assert canonical.payment_method == "card"
      assert canonical.payment_method_type == "credit_card"
      assert canonical.payment_method_details["last4"] == "4242"
    end
  end

  defp valid_payload(overrides) do
    Map.merge(
      %{
        "payment_id" => "pay_123",
        "connection_id" => "conn_123",
        "amount" => "10.00",
        "currency" => "USD",
        "status" => "completed"
      },
      overrides
    )
  end
end
