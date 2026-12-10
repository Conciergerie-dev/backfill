# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Contracts.Canonical.VendorBillStatus
  alias Backfill.Resources.Finance.VendorBill
  alias BackfillWeb.Api.ListFilters

  @approval_statuses Map.new(
                       VendorBillStatus.approval_values(),
                       &{&1, String.to_existing_atom(&1)}
                     )

  @proofs ~w(invoice receipt)

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      VendorBill
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum(
             base,
             :approval_status,
             params["status"],
             @approval_statuses,
             "status"
           ),
         {:ok, query} <- apply_proof(query, params["proof"]) do
      ListFilters.apply_date_range(query, :bill_date, params["start_date"], params["end_date"])
    end
  end

  defp apply_proof(query, value) when value in [nil, ""], do: {:ok, query}

  defp apply_proof(query, value) when value in @proofs,
    do: {:ok, filter(query, fragment("?->>'proof' = ?", metadata, ^value))}

  defp apply_proof(_query, _value),
    do: {:error, {:invalid_payload, %{"proof" => "must be one of: invoice, receipt"}}}

  def load_relationships(query) do
    load(query, :document_lines)
  end
end
