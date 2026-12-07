# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.FxRateIngestionWorker do
  @moduledoc "Fetches optional provider quotes without replacing manual or snapshotted rates."

  use Oban.Worker,
    queue: :policy_dispatch,
    max_attempts: 5,
    tags: ["fx_rates"],
    unique: [period: 86_400, fields: [:args]]

  alias Backfill.Domains.Finance
  alias Backfill.Finance.ConfiguredFxRateProvider
  alias Backfill.Money.OperationalEvents

  @impl true
  def perform(%Oban.Job{
        args: %{
          "tenant_id" => tenant_id,
          "rate_date" => rate_date,
          "base_currency" => base_currency,
          "currencies" => currencies
        }
      }) do
    with {:ok, date} <- Date.from_iso8601(rate_date) do
      ingest(tenant_id, date, base_currency, currencies, provider_module())
    end
  end

  @spec enqueue(String.t(), Date.t(), String.t(), [String.t()]) ::
          {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue(tenant_id, rate_date, base_currency, currencies) do
    %{
      "tenant_id" => tenant_id,
      "rate_date" => Date.to_iso8601(rate_date),
      "base_currency" => base_currency,
      "currencies" => currencies
    }
    |> new()
    |> Oban.insert()
  end

  @doc false
  def ingest(tenant_id, rate_date, base_currency, currencies, provider) do
    case provider.fetch_rates(rate_date, base_currency, currencies) do
      {:ok, quotes} ->
        persist_quotes(quotes, tenant_id, provider)

      {:error, error} ->
        OperationalEvents.record(tenant_id, :missing_rate,
          currency: Enum.join(currencies, ","),
          reason: inspect(error),
          source: "fx_rate_provider"
        )

        {:error, error}
    end
  end

  defp persist_quotes(quotes, tenant_id, provider) do
    Enum.reduce_while(quotes, :ok, fn quote, :ok ->
      case persist_quote(tenant_id, quote, provider) do
        :ok -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp persist_quote(tenant_id, quote, provider) do
    source = provider |> Module.split() |> List.last() |> Macro.underscore()

    existing =
      Finance.list_exchange_rates!(
        tenant: tenant_id,
        authorize?: false,
        query: [
          filter: [
            source: source,
            source_reference: quote.source_reference,
            from_currency: quote.from_currency,
            to_currency: quote.to_currency
          ]
        ]
      )

    if existing == [] do
      attrs =
        quote
        |> Map.take([
          :rate_date,
          :from_currency,
          :to_currency,
          :rate,
          :source_reference,
          :observed_at,
          :metadata
        ])
        |> Map.put(:tenant_id, tenant_id)
        |> Map.put(:source, source)
        |> Map.put_new(:observed_at, DateTime.utc_now())
        |> Map.put_new(:metadata, %{})

      case Finance.create_exchange_rate(attrs, tenant: tenant_id, authorize?: false) do
        {:ok, _rate} -> :ok
        {:error, error} -> {:error, error}
      end
    else
      :ok
    end
  end

  defp provider_module do
    Application.get_env(:backfill_core, :fx_rate_provider, ConfiguredFxRateProvider)
  end
end
