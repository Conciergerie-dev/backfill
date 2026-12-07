# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.JournalEntry.Line do
  @moduledoc """
  Canonical journal entry line.

  `account_id` is the authoritative account reference. `account_code` is only an
  optional display/snapshot value for source compatibility.
  """

  defstruct [
    :line_number,
    :line_ref,
    :account_id,
    :account_code,
    :debit_amount,
    :credit_amount,
    :transaction_currency,
    :transaction_debit_amount,
    :transaction_credit_amount,
    :functional_currency,
    :functional_debit_amount,
    :functional_credit_amount,
    :exchange_rate,
    :exchange_rate_date,
    :exchange_rate_source,
    :exchange_rate_metadata,
    :valuation_basis,
    :description,
    :class_id,
    :location_id,
    dimensions: %{},
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          line_number: integer() | nil,
          line_ref: String.t() | nil,
          account_id: String.t() | nil,
          account_code: String.t() | nil,
          debit_amount: Decimal.t() | nil,
          credit_amount: Decimal.t() | nil,
          transaction_currency: String.t() | nil,
          transaction_debit_amount: Decimal.t() | nil,
          transaction_credit_amount: Decimal.t() | nil,
          functional_currency: String.t() | nil,
          functional_debit_amount: Decimal.t() | nil,
          functional_credit_amount: Decimal.t() | nil,
          exchange_rate: Decimal.t() | nil,
          exchange_rate_date: Date.t() | nil,
          exchange_rate_source: String.t() | nil,
          exchange_rate_metadata: map() | nil,
          valuation_basis: atom() | String.t() | nil,
          description: String.t() | nil,
          class_id: String.t() | nil,
          location_id: String.t() | nil,
          dimensions: map(),
          metadata: map()
        }
end
