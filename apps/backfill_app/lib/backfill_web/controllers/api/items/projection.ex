# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Items.Projection do
  @moduledoc false

  alias Backfill.Contracts.Surface.ItemProjectionData
  alias Backfill.Contracts.Surface.ItemProjections
  alias Backfill.Contracts.Projection

  def project_item(item) do
    item
    |> ItemProjectionData.from_document()
    |> then(&Projection.project!(ItemProjections.api(), &1))
  end
end
