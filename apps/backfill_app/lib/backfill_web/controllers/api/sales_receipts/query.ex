# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesReceipts.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.SalesReceipt
  alias BackfillWeb.Api.ListFilters

  @statuses %{
    "approved" => :approved,
    "closed" => :approved,
    "draft" => :draft,
    "pending" => :pending_approval,
    "pending_approval" => :pending_approval,
    "rejected" => :rejected,
    "void" => :void
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      SalesReceipt
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)

    ListFilters.apply_enum(base, :approval_status, params["status"], @statuses, "status")
  end

  def load_relationships(query) do
    load(query, :document_lines)
  end
end
