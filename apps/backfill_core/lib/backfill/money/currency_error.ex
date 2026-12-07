# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.CurrencyError do
  @moduledoc """
  Typed error returned when a currency code or monetary value cannot be handled safely.
  """

  defexception [:reason, :value, :message]

  @impl true
  def exception(opts) do
    reason = Keyword.fetch!(opts, :reason)
    value = Keyword.get(opts, :value)

    message =
      case reason do
        :missing_currency ->
          "currency code is required"

        :invalid_currency ->
          "unsupported ISO 4217 currency code: #{inspect(value)}"

        :missing_exponent ->
          "currency does not define an ISO minor-unit exponent: #{inspect(value)}"

        :invalid_amount ->
          "money amount must be a Decimal, integer, or plain decimal string"

        :invalid_minor_units ->
          "minor-unit amount must be an integer"
      end

    %__MODULE__{reason: reason, value: value, message: message}
  end
end
