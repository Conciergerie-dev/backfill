# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.ValidatorTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Invoice
  alias Backfill.Contracts.Canonical.Invoice, as: CanonicalInvoiceContract
  alias Backfill.Contracts.Validator
  alias Backfill.Inbound.Payloads.Invoice, as: InvoicePayload

  describe "validate/2" do
    test "accepts canonical invoice maps that conform to the contract" do
      canonical_map = canonical_invoice_map()

      assert :ok = Validator.validate(CanonicalInvoiceContract, canonical_map)
    end

    test "returns normalized nested field errors for invalid canonical maps" do
      canonical_map =
        canonical_invoice_map()
        |> put_in(["lines", Access.at(0)], %{"description" => "Subscription"})

      assert {:error, errors} = Validator.validate(CanonicalInvoiceContract, canonical_map)
      assert "lines[0]" in Map.keys(errors)
      assert Enum.any?(errors["lines[0]"], &String.contains?(&1, "amount"))
    end
  end

  defp canonical_invoice_map do
    payload_attrs = %{
      "invoice_id" => "inv_#{System.unique_integer([:positive])}",
      "source_id" => "inv_#{System.unique_integer([:positive])}",
      "connection_id" => "conn_123",
      "currency" => "USD",
      "total_amount" => "100.00",
      "lines" => [
        %{
          "description" => "Subscription",
          "amount" => "100.00",
          "sku" => "sku_123"
        }
      ],
      "issued_at" => DateTime.utc_now(),
      "source_system" => "stripe"
    }

    {:ok, validated_payload} = InvoicePayload.validate(payload_attrs)

    validated_payload
    |> Invoice.from_payload()
    |> Invoice.to_map()
  end
end
