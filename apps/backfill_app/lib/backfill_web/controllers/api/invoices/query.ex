# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Invoices.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Finance.StatusFilters
  alias Backfill.Resources.Finance.Invoice
  alias BackfillWeb.Api.ListFilters

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      Invoice
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)
      |> load_relationships()

    with {:ok, query} <- StatusFilters.invoice(base, params["status"]),
         {:ok, query} <-
           ListFilters.apply_date_range(
             query,
             :document_date,
             params["start_date"],
             params["end_date"]
           ) do
      {:ok, query}
    else
      {:error, {:invalid_payload, _errors}} = error -> error
      {:error, message} -> {:error, {:invalid_payload, %{"status" => message}}}
    end
  end

  def load_relationships(query) do
    load(query, [:customer, :document_lines])
  end
end
