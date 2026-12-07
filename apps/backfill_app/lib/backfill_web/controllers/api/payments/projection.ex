# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Payments.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.PaymentProjectionData
  alias Backfill.Contracts.Surface.PaymentProjections
  alias Backfill.Contracts.Projection

  def project_payment(payment, payload) do
    payment
    |> PaymentProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(PaymentProjections.api(), &1))
  end
end
