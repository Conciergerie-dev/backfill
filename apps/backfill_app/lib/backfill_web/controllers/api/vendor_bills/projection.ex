# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.VendorBillProjectionData
  alias Backfill.Contracts.Surface.VendorBillProjections
  alias Backfill.Contracts.Projection

  def project_vendor_bill(vendor_bill, payload) do
    vendor_bill
    |> VendorBillProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(VendorBillProjections.api(), &1))
  end
end
