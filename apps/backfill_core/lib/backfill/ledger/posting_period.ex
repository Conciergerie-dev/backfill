# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.PostingPeriod do
  @moduledoc "Canonical formatting for the monthly posting period derived from a date."

  @spec for_date(Date.t() | nil) :: String.t() | nil
  def for_date(%Date{} = date), do: Calendar.strftime(date, "%Y-%m")
  def for_date(nil), do: nil
end
