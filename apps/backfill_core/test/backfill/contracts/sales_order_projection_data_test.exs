# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.SalesOrderProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.SalesOrderProjectionData

  test "serializes approval_status separately from customer-facing status" do
    projection =
      SalesOrderProjectionData.from_document(%{
        source_id: "so_1",
        document_number: "SO-001",
        customer_id: "customer_1",
        customer_name: "Acme",
        status: :open,
        approval_status: :approved,
        currency: "USD",
        total_amount: Decimal.new("125.00"),
        issued_at: ~U[2026-04-01 00:00:00Z],
        metadata: %{},
        document_lines: []
      })

    assert projection["status"] == "open"
    assert projection["approval_status"] == "approved"
  end
end
