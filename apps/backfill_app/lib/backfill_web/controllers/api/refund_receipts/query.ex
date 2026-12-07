# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RefundReceipts.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.RefundReceipt
  alias BackfillWeb.Api.ListFilters

  @status_values %{
    "pending" => :pending,
    "succeeded" => :succeeded,
    "failed" => :failed,
    "canceled" => :canceled
  }

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      RefundReceipt
      |> load([:customer, :document_lines])
      |> maybe_filter_customer(params["customer_id"])
      |> maybe_filter_payment(params["payment_id"])
      |> sort(document_date: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum(base, :status, params["status"], @status_values, "status") do
      ListFilters.apply_date_range(
        query,
        :document_date,
        params["start_date"],
        params["end_date"]
      )
    end
  end

  def load_relationships(query), do: load(query, [:customer, :document_lines])

  defp maybe_filter_customer(query, nil), do: query
  defp maybe_filter_customer(query, ""), do: query
  defp maybe_filter_customer(query, customer_id), do: filter(query, customer_id == ^customer_id)

  defp maybe_filter_payment(query, nil), do: query
  defp maybe_filter_payment(query, ""), do: query
  defp maybe_filter_payment(query, payment_id), do: filter(query, payment_id == ^payment_id)
end
