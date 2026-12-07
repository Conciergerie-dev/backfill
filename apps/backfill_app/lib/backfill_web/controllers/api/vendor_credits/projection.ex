# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.Projection do
  @moduledoc false

  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.VendorCreditProjectionData
  alias Backfill.Contracts.Surface.VendorCreditProjections

  def project_vendor_credit(vendor_credit) do
    vendor_credit
    |> VendorCreditProjectionData.from_document()
    |> then(&Projection.project!(VendorCreditProjections.api(), &1))
  end
end
