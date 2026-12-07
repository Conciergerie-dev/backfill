# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BillPayments.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.BillPaymentProjectionData
  alias Backfill.Contracts.Surface.BillPaymentProjections
  alias Backfill.Contracts.Projection

  def project_bill_payment(payment, payload) do
    payment
    |> BillPaymentProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(BillPaymentProjections.api(), &1))
  end
end
