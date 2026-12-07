# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Deposits.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.DepositProjectionData
  alias Backfill.Contracts.Surface.DepositProjections
  alias Backfill.Contracts.Projection

  def project_deposit(deposit, payload) do
    deposit
    |> DepositProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(DepositProjections.api(), &1))
  end
end
