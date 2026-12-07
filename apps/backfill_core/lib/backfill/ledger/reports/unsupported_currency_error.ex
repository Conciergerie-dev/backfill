# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.UnsupportedCurrencyError do
  @moduledoc "Raised when a report would aggregate native amounts in an unsupported currency."

  defexception [:report, :expected_currency, :currencies]

  @impl true
  def message(error) do
    currencies = Enum.join(error.currencies, ", ")

    "#{error.report} is unavailable because it contains amounts in #{currencies}; " <>
      "only #{error.expected_currency} amounts can be aggregated safely"
  end
end
