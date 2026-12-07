# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Invoices.ParamsTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Api.Invoices.Params

  test "normalize_update_payload does not coerce a missing currency to USD" do
    invoice = %{
      source_id: "invoice-1",
      source_system: "api",
      connection_id: nil,
      subsidiary_id: nil,
      currency: nil,
      total_amount: Decimal.new("12.34"),
      document_number: "INV-1",
      customer_id: nil,
      document_date: ~D[2026-07-15],
      effective_date: ~D[2026-07-15],
      due_date: nil
    }

    payload = Params.normalize_update_payload(invoice, %{}, %{})

    refute Map.has_key?(payload, "currency")
    refute Enum.any?(payload, fn {_key, value} -> value == "USD" end)
  end

  test "normalize_update_payload preserves an explicit historical currency" do
    invoice = %{
      source_id: "invoice-1",
      source_system: "api",
      connection_id: nil,
      subsidiary_id: nil,
      currency: "JPY",
      total_amount: Decimal.new("1200"),
      document_number: "INV-1",
      customer_id: nil,
      document_date: ~D[2026-07-15],
      effective_date: ~D[2026-07-15],
      due_date: nil
    }

    assert Params.normalize_update_payload(invoice, %{}, %{})["currency"] == "JPY"
  end
end
