# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.QuoteProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.QuoteProjectionData

  test "serializes approval_status separately from customer-facing status" do
    projection =
      QuoteProjectionData.from_document(%{
        source_id: "quote_1",
        document_number: "Q-001",
        customer_id: "customer_1",
        customer_name: "Acme",
        status: :draft,
        approval_status: :pending_approval,
        currency: "USD",
        total_amount: Decimal.new("125.00"),
        issued_at: ~U[2026-04-01 00:00:00Z],
        expires_at: ~U[2026-05-01 00:00:00Z],
        metadata: %{},
        document_lines: []
      })

    assert projection["status"] == "draft"
    assert projection["approval_status"] == "pending_approval"
  end
end
