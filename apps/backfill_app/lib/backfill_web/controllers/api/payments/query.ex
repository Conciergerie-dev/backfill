# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Payments.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.Payment
  alias BackfillWeb.Api.ListFilters

  @statuses %{
    "pending" => :pending,
    "completed" => :completed,
    "failed" => :failed,
    "refunded" => :refunded,
    "void" => :void
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      Payment
      |> maybe_filter_invoice(params["invoice_id"])
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)
      |> load(:customer)

    with {:ok, query} <-
           ListFilters.apply_enum(base, :status, params["status"], @statuses, "status") do
      ListFilters.apply_date_range(
        query,
        :occurred_at,
        params["start_date"],
        params["end_date"],
        :datetime
      )
    end
  end

  defp maybe_filter_invoice(query, nil), do: query
  defp maybe_filter_invoice(query, ""), do: query
  defp maybe_filter_invoice(query, invoice_id), do: filter(query, invoice_id == ^invoice_id)
end
