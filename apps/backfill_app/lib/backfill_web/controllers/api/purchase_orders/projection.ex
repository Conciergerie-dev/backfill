# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PurchaseOrders.Projection do
  @moduledoc false

  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.PurchaseOrderProjectionData
  alias Backfill.Contracts.Surface.PurchaseOrderProjections

  def project_purchase_order(purchase_order) do
    purchase_order
    |> PurchaseOrderProjectionData.from_document()
    |> then(&Projection.project!(PurchaseOrderProjections.api(), &1))
  end
end
