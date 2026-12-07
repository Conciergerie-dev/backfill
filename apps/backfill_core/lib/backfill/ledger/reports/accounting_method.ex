# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.AccountingMethod do
  @moduledoc """
  Supported accounting basis for ledger financial statements.

  Cash-basis statements require settlement-based recognition. Filtering accrual
  journal entries by account type cannot provide that recognition.
  """

  @doc "Returns the supported basis, rejecting unsupported methods before reading ledger data."
  def resolve!(opts) do
    case Keyword.get(opts, :accounting_method, :accrual) do
      :accrual -> :accrual
      _ -> raise ArgumentError, "Only accrual-basis financial statements are supported."
    end
  end
end
