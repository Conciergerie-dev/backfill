# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Invoices.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.InvoiceProjectionData
  alias Backfill.Contracts.Surface.InvoiceProjections
  alias Backfill.Contracts.Projection

  def project_invoice(invoice, payload \\ %{}) do
    invoice
    |> InvoiceProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(InvoiceProjections.api(), &1))
  end
end
