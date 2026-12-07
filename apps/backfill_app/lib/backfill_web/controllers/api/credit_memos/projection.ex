# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.CreditMemos.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.CreditMemoProjectionData
  alias Backfill.Contracts.Surface.CreditMemoProjections
  alias Backfill.Contracts.Projection

  def project_credit_memo(credit_memo, payload) do
    credit_memo
    |> CreditMemoProjectionData.from_document(payload: payload)
    |> then(&Projection.project!(CreditMemoProjections.api(), &1))
  end
end
