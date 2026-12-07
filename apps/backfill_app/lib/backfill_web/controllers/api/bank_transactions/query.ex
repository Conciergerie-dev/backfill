# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransactions.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Resources.Finance.BankTransaction
  alias BackfillWeb.Api.ControllerHelpers, as: H

  def list(params, parsed) do
    BankTransaction
    |> maybe_filter_bank_account(params["bank_account_id"])
    |> maybe_filter_status(parsed.status)
    |> maybe_filter_date_range(parsed.start_date, parsed.end_date)
    |> sort(posted_at: :desc)
    |> offset(parsed.offset)
    |> limit(parsed.limit)
    |> H.apply_sort(parsed.sort)
  end

  def pending(params, parsed) do
    BankTransaction
    |> filter(status == :pending)
    |> maybe_filter_bank_account(params["bank_account_id"])
    |> sort(posted_at: :desc)
    |> offset(parsed.offset)
    |> limit(parsed.limit)
    |> H.apply_sort(parsed.sort)
  end

  defp maybe_filter_bank_account(query, nil), do: query

  defp maybe_filter_bank_account(query, account_id),
    do: filter(query, bank_account_id == ^account_id)

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: filter(query, status == ^status)

  defp maybe_filter_date_range(query, nil, nil), do: query

  defp maybe_filter_date_range(query, start_date, nil),
    do: filter(query, posted_at >= ^start_date)

  defp maybe_filter_date_range(query, nil, end_date), do: filter(query, posted_at <= ^end_date)

  defp maybe_filter_date_range(query, start_date, end_date) do
    query
    |> maybe_filter_date_range(start_date, nil)
    |> maybe_filter_date_range(nil, end_date)
  end
end
