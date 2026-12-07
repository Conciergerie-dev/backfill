# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.SalesReceiptTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.Payloads.SalesReceipt, as: SalesReceiptPayload

  describe "validate/1" do
    test "accepts a valid payload" do
      assert {:ok, payload} = SalesReceiptPayload.validate(valid_payload(%{}))

      assert payload.receipt_id == "sr_123"
      assert payload.total_amount == "100.00"
      assert payload.revenue_account_id == nil
    end

    test "accepts revenue account id as an authored canonical field" do
      assert {:ok, payload} =
               SalesReceiptPayload.validate(
                 valid_payload(%{"revenue_account_id" => "revenue-account-123"})
               )

      assert payload.revenue_account_id == "revenue-account-123"
    end

    test "rejects authored totals with string keys" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{
                 "totals" => %{"subtotal" => "100.00", "tax" => "0.00", "total" => "100.00"}
               })
               |> SalesReceiptPayload.validate()

      assert Map.fetch!(errors, :totals) == [
               "totals are computed by Backfill and cannot be set by the caller"
             ]
    end

    test "rejects authored totals with atom keys" do
      assert {:error, {:invalid_payload, errors}} =
               valid_payload(%{})
               |> Map.put(:totals, %{subtotal: "100.00", total: "100.00"})
               |> SalesReceiptPayload.validate()

      assert Map.fetch!(errors, :totals) == [
               "totals are computed by Backfill and cannot be set by the caller"
             ]
    end
  end

  defp valid_payload(overrides) do
    Map.merge(
      %{
        "receipt_id" => "sr_123",
        "currency" => "USD",
        "total_amount" => "100.00"
      },
      overrides
    )
  end
end
