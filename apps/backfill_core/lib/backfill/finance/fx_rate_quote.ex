# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRateQuote do
  @moduledoc "Immutable, provenance-carrying result of an exchange-rate lookup."

  @enforce_keys [
    :rate,
    :from_currency,
    :to_currency,
    :requested_date,
    :effective_date,
    :source,
    :lookup_method,
    :rate_record_ids
  ]
  defstruct @enforce_keys ++ [metadata: %{}]

  @type t :: %__MODULE__{
          rate: Decimal.t(),
          from_currency: String.t(),
          to_currency: String.t(),
          requested_date: Date.t(),
          effective_date: Date.t(),
          source: String.t(),
          lookup_method: atom(),
          rate_record_ids: [Ecto.UUID.t()],
          metadata: map()
        }
end
