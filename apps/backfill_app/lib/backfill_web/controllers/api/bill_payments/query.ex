# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BillPayments.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.BillPayment

  def build_index_query(params, %{limit: limit, offset: offset}) do
    BillPayment
    |> maybe_filter_status(params["status"])
    |> sort(payment_date: :desc, inserted_at: :desc)
    |> offset(offset)
    |> limit(limit)
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, ""), do: query
  defp maybe_filter_status(query, status), do: filter(query, status == ^status)
end
