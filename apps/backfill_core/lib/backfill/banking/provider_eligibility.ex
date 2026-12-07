# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Banking.ProviderEligibility do
  @moduledoc """
  Determines which countries a tenant can link bank accounts in.

  Tenants with the `:multi_currency` capability can link accounts in any
  configured provider country. Other tenants can link accounts only in their
  own country when the provider covers it.
  """

  @spec countries(:stripe_financial_connections, struct() | map()) ::
          {:ok, [String.t()]} | {:error, :bank_country_unsupported}
  def countries(:stripe_financial_connections, tenant) do
    configured =
      Application.get_env(:backfill_core, __MODULE__, [])
      |> Keyword.get(:stripe_financial_connections_countries)
      |> case do
        nil -> System.get_env("STRIPE_FINANCIAL_CONNECTIONS_COUNTRIES", "US")
        countries -> countries
      end
      |> normalize_countries()

    tenant_country = tenant_value(tenant, :country)
    capability = tenant_value(tenant, :currency_capability)

    eligible =
      if capability == :multi_currency do
        configured
      else
        Enum.filter(configured, &(&1 == tenant_country))
      end

    case eligible do
      [] -> {:error, :bank_country_unsupported}
      countries -> {:ok, countries}
    end
  end

  defp normalize_countries(countries) when is_binary(countries) do
    countries
    |> String.split(",", trim: true)
    |> normalize_countries()
  end

  defp normalize_countries(countries) when is_list(countries) do
    countries
    |> Enum.map(&(to_string(&1) |> String.trim() |> String.upcase()))
    |> Enum.filter(&Regex.match?(~r/^[A-Z]{2}$/, &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp normalize_countries(_countries), do: []

  defp tenant_value(tenant, key) when is_map(tenant),
    do: Map.get(tenant, key) || Map.get(tenant, Atom.to_string(key))
end
