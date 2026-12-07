# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesReceipts.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.SalesReceiptProjectionData
  alias Backfill.Contracts.Surface.SalesReceiptProjections
  alias Backfill.Contracts.Projection

  def project_sales_receipt(sales_receipt, payload) do
    sales_receipt
    |> SalesReceiptProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(SalesReceiptProjections.api(), &1))
  end
end
