# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RefundReceipts.Projection do
  @moduledoc false

  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.RefundReceiptProjectionData
  alias Backfill.Contracts.Surface.RefundReceiptProjections

  def project_refund_receipt(refund_receipt, payload \\ %{}) do
    refund_receipt
    |> RefundReceiptProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(RefundReceiptProjections.api(), &1))
  end
end
