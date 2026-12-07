# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.CountryCode do
  @moduledoc """
  Resolves free-text country names/aliases to ISO 3166-1 alpha-2 codes.

  Used to backfill the `country_code` column when upstream connectors only
  supply the long-form country name. Replaces the broken
  `upcase(left(country, 2))` derivation (which produces garbage like "UN"
  for "United States").

  The table is hand-maintained: common countries plus frequent aliases
  (e.g. "US", "USA", "U.S.", "United States"). Unknown input returns `nil`
  from `resolve/1` and raises from `resolve!/1`.
  """

  @aliases %{
    # North America
    "us" => "US",
    "usa" => "US",
    "u.s." => "US",
    "u.s.a." => "US",
    "united states" => "US",
    "united states of america" => "US",
    "america" => "US",
    "ca" => "CA",
    "can" => "CA",
    "canada" => "CA",
    "mx" => "MX",
    "mex" => "MX",
    "mexico" => "MX",
    # UK & Ireland
    "uk" => "GB",
    "u.k." => "GB",
    "gb" => "GB",
    "great britain" => "GB",
    "united kingdom" => "GB",
    "england" => "GB",
    "scotland" => "GB",
    "wales" => "GB",
    "northern ireland" => "GB",
    "ie" => "IE",
    "ireland" => "IE",
    # Europe
    "de" => "DE",
    "germany" => "DE",
    "deutschland" => "DE",
    "fr" => "FR",
    "france" => "FR",
    "es" => "ES",
    "spain" => "ES",
    "it" => "IT",
    "italy" => "IT",
    "nl" => "NL",
    "netherlands" => "NL",
    "holland" => "NL",
    "be" => "BE",
    "belgium" => "BE",
    "ch" => "CH",
    "switzerland" => "CH",
    "at" => "AT",
    "austria" => "AT",
    "se" => "SE",
    "sweden" => "SE",
    "no" => "NO",
    "norway" => "NO",
    "dk" => "DK",
    "denmark" => "DK",
    "fi" => "FI",
    "finland" => "FI",
    "pl" => "PL",
    "poland" => "PL",
    "pt" => "PT",
    "portugal" => "PT",
    "gr" => "GR",
    "greece" => "GR",
    "cz" => "CZ",
    "czech republic" => "CZ",
    "czechia" => "CZ",
    # Asia-Pacific
    "au" => "AU",
    "australia" => "AU",
    "nz" => "NZ",
    "new zealand" => "NZ",
    "jp" => "JP",
    "japan" => "JP",
    "cn" => "CN",
    "china" => "CN",
    "hk" => "HK",
    "hong kong" => "HK",
    "sg" => "SG",
    "singapore" => "SG",
    "in" => "IN",
    "india" => "IN",
    "kr" => "KR",
    "south korea" => "KR",
    "korea" => "KR",
    "tw" => "TW",
    "taiwan" => "TW",
    "th" => "TH",
    "thailand" => "TH",
    "ph" => "PH",
    "philippines" => "PH",
    "my" => "MY",
    "malaysia" => "MY",
    "id" => "ID",
    "indonesia" => "ID",
    "vn" => "VN",
    "vietnam" => "VN",
    # Latin America
    "br" => "BR",
    "brazil" => "BR",
    "brasil" => "BR",
    "ar" => "AR",
    "argentina" => "AR",
    "cl" => "CL",
    "chile" => "CL",
    "co" => "CO",
    "colombia" => "CO",
    "pe" => "PE",
    "peru" => "PE",
    # Middle East & Africa
    "il" => "IL",
    "israel" => "IL",
    "ae" => "AE",
    "uae" => "AE",
    "united arab emirates" => "AE",
    "sa" => "SA",
    "saudi arabia" => "SA",
    "za" => "ZA",
    "south africa" => "ZA",
    "ng" => "NG",
    "nigeria" => "NG",
    "eg" => "EG",
    "egypt" => "EG",
    "ke" => "KE",
    "kenya" => "KE",
    "tr" => "TR",
    "turkey" => "TR",
    "turkiye" => "TR"
  }

  @doc """
  Resolve a country name or alias to its ISO 3166-1 alpha-2 code.

  Returns `nil` for unknown or blank input.

  ## Examples

      iex> CountryCode.resolve("United States")
      "US"

      iex> CountryCode.resolve("us")
      "US"

      iex> CountryCode.resolve("Atlantis")
      nil
  """
  @spec resolve(String.t() | nil) :: String.t() | nil
  def resolve(nil), do: nil
  def resolve(""), do: nil

  def resolve(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.downcase()

    cond do
      normalized == "" -> nil
      Map.has_key?(@aliases, normalized) -> @aliases[normalized]
      alpha2?(normalized) -> String.upcase(normalized)
      true -> nil
    end
  end

  def resolve(_), do: nil

  @doc """
  Same as `resolve/1` but raises `ArgumentError` on unknown input.
  Use only where the upstream is trusted to supply a valid country.
  """
  @spec resolve!(String.t()) :: String.t()
  def resolve!(value) do
    case resolve(value) do
      nil -> raise ArgumentError, "unknown country: #{inspect(value)}"
      code -> code
    end
  end

  defp alpha2?(<<a, b>>) when a in ?a..?z and b in ?a..?z, do: true
  defp alpha2?(_), do: false
end
