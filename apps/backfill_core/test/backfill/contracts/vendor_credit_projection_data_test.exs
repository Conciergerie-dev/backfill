# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.VendorCreditProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.VendorCreditProjectionData

  test "projects normalized accounting dates from resource fields" do
    projection =
      VendorCreditProjectionData.from_document(%{
        source_id: "vc-source",
        document_number: "VC-001",
        approval_status: :approved,
        application_status: :open,
        currency: "USD",
        total_amount: Decimal.new("150.00"),
        amount_remaining: Decimal.new("150.00"),
        document_date: ~D[2026-04-02],
        effective_date: ~D[2026-04-03],
        credit_date: ~D[2026-04-01],
        source_system: "manual",
        metadata: %{}
      })

    assert projection["approval_status"] == "approved"
    assert projection["application_status"] == "open"
    assert projection["document_date"] == ~D[2026-04-02]
    assert projection["effective_date"] == ~D[2026-04-03]
    assert projection["credit_date"] == ~D[2026-04-01]
  end

  test "falls back from credit date when normalized dates are absent" do
    projection =
      VendorCreditProjectionData.from_document(%{
        approval_status: :approved,
        application_status: :open,
        credit_date: ~D[2026-04-01]
      })

    assert projection["document_date"] == ~D[2026-04-01]
    assert projection["effective_date"] == ~D[2026-04-01]
  end
end
