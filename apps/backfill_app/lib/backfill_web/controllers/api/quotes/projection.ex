# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Quotes.Projection do
  @moduledoc false

  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface.QuoteProjectionData
  alias Backfill.Contracts.Surface.QuoteProjections

  def project_quote(quote) do
    quote
    |> QuoteProjectionData.from_document()
    |> then(&Projection.project!(QuoteProjections.api(), &1))
  end
end
