# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.ConfiguredFxRateProvider do
  @moduledoc "Req-based adapter for a configured JSON exchange-rate endpoint."

  @behaviour Backfill.Finance.FxRateProvider

  alias Backfill.Money.Currency

  @impl true
  def fetch_rates(date, base_currency, currencies) do
    base_currency = Currency.normalize_code!(base_currency)

    with {:ok, url} <- configured_url(),
         {:ok, response} <-
           Req.get(
             url,
             Keyword.merge(
               [
                 params: [
                   date: Date.to_iso8601(date),
                   base: base_currency,
                   symbols: Enum.map_join(currencies, ",", &Currency.normalize_code!/1)
                 ],
                 headers: request_headers(),
                 receive_timeout: 15_000,
                 retry: :transient
               ],
               Application.get_env(:backfill_core, :fx_rate_provider_req_options, [])
             )
           ),
         :ok <- successful_status(response.status),
         {:ok, rates, effective_date} <- parse_body(response.body, date, base_currency) do
      observed_at = DateTime.utc_now()

      normalize_rates(rates, base_currency, date, effective_date, observed_at)
    end
  rescue
    error -> {:error, error}
  end

  defp configured_url do
    case Application.get_env(:backfill_core, :fx_rate_provider_url) ||
           System.get_env("FX_RATE_PROVIDER_URL") do
      url when is_binary(url) and url != "" -> {:ok, url}
      _ -> {:error, :provider_not_configured}
    end
  end

  defp request_headers do
    case Application.get_env(:backfill_core, :fx_rate_provider_api_key) ||
           System.get_env("FX_RATE_PROVIDER_API_KEY") do
      key when is_binary(key) and key != "" -> [{"authorization", "Bearer #{key}"}]
      _ -> []
    end
  end

  defp successful_status(status) when status in 200..299, do: :ok
  defp successful_status(status), do: {:error, {:provider_http_status, status}}

  defp parse_body(%{"rates" => rates} = body, fallback_date, requested_base)
       when is_map(rates) do
    response_base = Map.get(body, "base", requested_base)

    with ^requested_base <- Currency.normalize_code!(response_base),
         {:ok, effective_date} <-
           Date.from_iso8601(Map.get(body, "date", Date.to_iso8601(fallback_date))) do
      {:ok, rates, effective_date}
    else
      normalized_base when is_binary(normalized_base) ->
        {:error, {:unexpected_provider_base, normalized_base}}

      error ->
        error
    end
  end

  defp parse_body(_body, _fallback_date, _requested_base),
    do: {:error, :invalid_provider_response}

  defp normalize_rates(rates, base_currency, requested_date, effective_date, observed_at) do
    Enum.reduce_while(rates, {:ok, []}, fn {currency, provider_rate}, {:ok, quotes} ->
      case provider_quote(
             currency,
             provider_rate,
             base_currency,
             requested_date,
             effective_date,
             observed_at
           ) do
        {:ok, quote} -> {:cont, {:ok, [quote | quotes]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, quotes} -> {:ok, Enum.reverse(quotes)}
      error -> error
    end
  end

  defp provider_quote(
         currency,
         provider_rate,
         base_currency,
         requested_date,
         effective_date,
         observed_at
       ) do
    normalized_currency = Currency.normalize_code!(currency)

    with {:ok, rate} <- Decimal.cast(provider_rate),
         true <- Decimal.positive?(rate) do
      {:ok,
       %{
         from_currency: normalized_currency,
         to_currency: base_currency,
         rate: rate |> then(&Decimal.div(Decimal.new(1), &1)) |> Decimal.to_string(:normal),
         rate_date: effective_date,
         source_reference:
           "#{Date.to_iso8601(effective_date)}:#{normalized_currency}:#{base_currency}",
         observed_at: observed_at,
         metadata: %{"requested_date" => Date.to_iso8601(requested_date)}
       }}
    else
      _ -> {:error, {:invalid_provider_rate, currency, provider_rate}}
    end
  end
end
