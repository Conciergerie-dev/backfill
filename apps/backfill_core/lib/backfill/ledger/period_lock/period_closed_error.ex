# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.PeriodLock.PeriodClosedError do
  @moduledoc """
  Structured error returned when journal entry persistence targets a closed period.
  """

  @type t :: %__MODULE__{
          entry_date: Date.t() | nil,
          closed_through: Date.t() | nil,
          reason: String.t() | nil,
          type: :period_closed
        }

  defexception [:entry_date, :closed_through, :reason, type: :period_closed]

  @impl true
  def message(%__MODULE__{reason: reason}) when is_binary(reason), do: reason
  def message(_error), do: "The accounting period is closed."
end
