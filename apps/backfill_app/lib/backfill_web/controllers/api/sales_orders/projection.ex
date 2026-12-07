# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesOrders.Projection do
  @moduledoc false

  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.SalesOrderProjectionData
  alias Backfill.Contracts.Surface.SalesOrderProjections

  def project_sales_order(sales_order) do
    sales_order
    |> SalesOrderProjectionData.from_document()
    |> then(&Projection.project!(SalesOrderProjections.api(), &1))
  end
end
