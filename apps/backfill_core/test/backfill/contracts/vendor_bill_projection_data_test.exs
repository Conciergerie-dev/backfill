# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.VendorBillProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.VendorBillProjectionData

  test "projects explicit workflow and normalized accounting dates from resource fields" do
    projection =
      VendorBillProjectionData.from_document(%{
        id: "bill-id",
        source_id: "source-bill-id",
        source_system: "manual",
        connection_id: "connection-id",
        document_number: "VB-001",
        approval_status: :approved,
        currency: "USD",
        total_amount: Decimal.new("125.00"),
        document_date: ~D[2026-04-02],
        effective_date: ~D[2026-04-03],
        bill_date: ~D[2026-04-01],
        due_date: ~D[2026-04-30],
        vendor_id: "vendor-id",
        is_1099_eligible: true,
        form_1099_type: "1099-NEC",
        document_lines: [],
        metadata: %{}
      })

    assert projection["status"] == "approved"
    assert projection["approval_status"] == "approved"
    assert projection["document_date"] == ~D[2026-04-02]
    assert projection["effective_date"] == ~D[2026-04-03]
    assert projection["bill_date"] == ~D[2026-04-01]
    assert projection["is_1099_eligible"] == true
    assert projection["form_1099_type"] == "1099-NEC"
  end

  test "falls back from bill date when normalized dates are absent" do
    projection =
      VendorBillProjectionData.from_document(%{
        approval_status: :draft,
        bill_date: ~D[2026-04-01],
        document_lines: []
      })

    assert projection["document_date"] == ~D[2026-04-01]
    assert projection["effective_date"] == ~D[2026-04-01]
  end
end
