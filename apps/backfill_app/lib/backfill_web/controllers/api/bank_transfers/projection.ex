# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransfers.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.BankTransferProjectionData
  alias Backfill.Contracts.Surface.BankTransferProjections
  alias Backfill.Contracts.Projection

  def project_bank_transfer(bank_transfer, payload) do
    bank_transfer
    |> BankTransferProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(BankTransferProjections.api(), &1))
  end
end
