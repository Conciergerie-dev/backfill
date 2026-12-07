# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Quotes.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.Quote
  alias BackfillWeb.Api.ListFilters

  @status_values %{
    "draft" => :draft,
    "open" => :open,
    "accepted" => :accepted,
    "expired" => :expired,
    "void" => :void
  }

  @approval_values %{
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "approved" => :approved,
    "rejected" => :rejected,
    "void" => :void
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      Quote
      |> load([:customer, :document_lines])
      |> maybe_filter_customer(params["customer_id"])
      |> sort(issued_at: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum(base, :status, params["status"], @status_values, "status"),
         {:ok, query} <-
           ListFilters.apply_enum(
             query,
             :approval_status,
             params["approval_status"],
             @approval_values,
             "approval_status"
           ) do
      ListFilters.apply_date_range(
        query,
        :issued_at,
        params["start_date"],
        params["end_date"],
        :datetime
      )
    end
  end

  def load_relationships(query), do: load(query, [:customer, :document_lines])

  defp maybe_filter_customer(query, nil), do: query
  defp maybe_filter_customer(query, ""), do: query
  defp maybe_filter_customer(query, customer_id), do: filter(query, customer_id == ^customer_id)
end
