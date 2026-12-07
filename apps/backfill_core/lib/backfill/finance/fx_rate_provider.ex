# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRateProvider do
  @moduledoc "Contract for optional external exchange-rate feeds."

  @type quote :: %{
          required(:from_currency) => String.t(),
          required(:to_currency) => String.t(),
          required(:rate) => Decimal.t() | String.t(),
          required(:rate_date) => Date.t(),
          required(:source_reference) => String.t(),
          optional(:observed_at) => DateTime.t(),
          optional(:metadata) => map()
        }

  @callback fetch_rates(Date.t(), String.t(), [String.t()]) ::
              {:ok, [quote()]} | {:error, term()}
end
