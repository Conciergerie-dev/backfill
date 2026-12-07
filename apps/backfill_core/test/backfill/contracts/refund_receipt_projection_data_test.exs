# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.RefundReceiptProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.RefundReceiptProjectionData

  test "projects normalized accounting dates from resource fields" do
    projection =
      RefundReceiptProjectionData.from_document(%{
        source_id: "ref-source",
        document_number: "RR-001",
        status: :succeeded,
        currency: "USD",
        total_amount: Decimal.new("150.00"),
        document_date: ~D[2026-04-02],
        effective_date: ~D[2026-04-03],
        refund_date: ~U[2026-04-01 12:00:00Z],
        metadata: %{}
      })

    assert projection["status"] == "succeeded"
    assert projection["document_date"] == ~D[2026-04-02]
    assert projection["effective_date"] == ~D[2026-04-03]
    assert projection["refund_date"] == ~U[2026-04-01 12:00:00Z]
  end

  test "falls back from refund date when normalized dates are absent" do
    projection =
      RefundReceiptProjectionData.from_document(%{
        status: :succeeded,
        refund_date: ~U[2026-04-01 12:00:00Z]
      })

    assert projection["document_date"] == ~D[2026-04-01]
    assert projection["effective_date"] == ~D[2026-04-01]
  end

  test "derives non-zero rollups and stable keys from legacy string-key JSONB lines" do
    lines = [
      %{"line_ref" => "legacy-product", "line_type" => "product", "amount" => "100.00"},
      %{"line_ref" => "legacy-tax", "line_type" => "tax", "amount" => "8.25"},
      %{"line_ref" => "legacy-discount", "line_type" => "discount", "amount" => "5.00"}
    ]

    projection =
      RefundReceiptProjectionData.from_document(
        %{
          source_id: "legacy-refund",
          status: :succeeded,
          currency: "USD",
          total_amount: Decimal.new("103.25"),
          metadata: %{}
        },
        payload: %{"lines" => lines}
      )

    assert Decimal.equal?(projection["subtotal"], Decimal.new("100.00"))
    assert Decimal.equal?(projection["tax_amount"], Decimal.new("8.25"))
    assert Decimal.equal?(projection["discount_amount"], Decimal.new("5.00"))

    assert Enum.map(projection["lines"], &{&1["line_key"], &1["line_ref"]}) == [
             {"legacy-product", "legacy-product"},
             {"legacy-tax", "legacy-tax"},
             {"legacy-discount", "legacy-discount"}
           ]
  end
end
