# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorCurrencyCapabilities do
  @moduledoc """
  Closed connector currency contract used at deploy, connection activation, and ingest.

  Provider amounts may arrive in major or minor units, but canonical payloads are always
  major-unit decimals. The declaration records that boundary and prevents the host from
  treating an unsupported or unlabeled provider amount as tenant functional currency.
  """

  alias Backfill.Money.Currency

  @amount_units MapSet.new(~w(major minor))
  @tax_modes MapSet.new(~w(source inclusive exclusive not_applicable))
  @settlement_modes MapSet.new(~w(preserved configurable not_available))
  @fx_modes MapSet.new(~w(source partial not_available))

  @currency_setting_keys ~w(
    currency currency_code expected_currency settlement_currency home_currency
    company_currency organization_currency base_currency_code
  )

  @spec validate_manifest(map()) :: :ok | {:error, String.t()}
  def validate_manifest(%{"currencyCapabilities" => capabilities}) when is_map(capabilities) do
    with :ok <- validate_currencies(capabilities["currencies"]),
         :ok <- validate_enum(capabilities, "amountUnit", @amount_units),
         :ok <- validate_enum(capabilities, "taxInclusivity", @tax_modes),
         :ok <- validate_enum(capabilities, "settlementCurrency", @settlement_modes),
         :ok <- validate_enum(capabilities, "fxRates", @fx_modes) do
      validate_country_restrictions(capabilities["countryRestrictions"])
    end
  end

  def validate_manifest(_manifest),
    do: {:error, "Connector manifest must declare currencyCapabilities"}

  @spec validate_settings(map(), map(), map()) :: :ok | {:error, String.t()}
  def validate_settings(manifest, settings, tenant)
      when is_map(manifest) and is_map(settings) and is_map(tenant) do
    with :ok <- validate_manifest(manifest),
         :ok <- validate_tenant_country(manifest, tenant),
         :ok <- validate_declared_setting_currencies(manifest, settings) do
      validate_tenant_setting_currencies(settings, tenant)
    end
  end

  def validate_settings(_manifest, _settings, _tenant),
    do: {:error, "Connector currency settings require manifest, settings, and tenant maps"}

  @spec validate_payload(map(), map(), struct() | map()) :: :ok | {:error, String.t()}
  def validate_payload(manifest, payload, tenant) when is_map(manifest) and is_map(payload) do
    with :ok <- validate_manifest(manifest),
         {:ok, currencies} <- payload_currencies(payload),
         :ok <- validate_supported_currencies(manifest, currencies),
         :ok <- validate_tenant_payload_currencies(tenant, currencies) do
      validate_settlement_currency(manifest, payload)
    end
  end

  def validate_payload(_manifest, _payload, _tenant),
    do: {:error, "Connector currency validation requires a manifest and canonical payload"}

  defp validate_currencies(%{"mode" => "pass_through"} = config) do
    if Map.keys(config) == ["mode"], do: :ok, else: invalid("currencies pass_through shape")
  end

  defp validate_currencies(%{"mode" => "allowlist", "values" => values}) when is_list(values) do
    case normalize_codes(values) do
      {:ok, normalized} ->
        cond do
          normalized == [] ->
            invalid("currencies.values must contain at least one ISO 4217 code")

          normalized == values and length(normalized) == length(Enum.uniq(normalized)) ->
            :ok

          true ->
            invalid("currencies.values must contain unique uppercase ISO 4217 codes")
        end

      {:error, value} ->
        invalid("currencies.values contains invalid ISO 4217 code #{inspect(value)}")
    end
  end

  defp validate_currencies(_config),
    do: invalid("currencies must be pass_through or a non-empty allowlist")

  defp validate_country_restrictions(%{"mode" => "provider"}), do: :ok

  defp validate_country_restrictions(%{"mode" => "allowlist", "countries" => countries})
       when is_list(countries) and countries != [] do
    if Enum.all?(countries, &valid_country?/1) do
      :ok
    else
      invalid("countryRestrictions.countries must contain ISO 3166-1 alpha-2 codes")
    end
  end

  defp validate_country_restrictions(_config),
    do: invalid("countryRestrictions must be provider or a non-empty allowlist")

  defp validate_enum(capabilities, key, allowed) do
    value = capabilities[key]

    if MapSet.member?(allowed, value) do
      :ok
    else
      invalid("#{key} must be one of #{allowed |> Enum.sort() |> Enum.join(", ")}")
    end
  end

  defp validate_tenant_country(
         %{
           "currencyCapabilities" => %{
             "countryRestrictions" => %{"mode" => "allowlist", "countries" => countries}
           }
         },
         tenant
       ) do
    country = tenant_value(tenant, :country)

    if country in countries do
      :ok
    else
      {:error, "Connector is not available for tenant country #{inspect(country)}"}
    end
  end

  defp validate_tenant_country(_manifest, _tenant), do: :ok

  defp validate_declared_setting_currencies(manifest, settings) do
    validate_supported_currencies(manifest, declared_currency_values(settings))
  end

  defp validate_tenant_setting_currencies(settings, tenant) do
    validate_tenant_payload_currencies(tenant, declared_currency_values(settings))
  end

  defp declared_currency_values(settings) do
    settings
    |> Enum.filter(fn {key, value} -> key in @currency_setting_keys and present?(value) end)
    |> Enum.map(&elem(&1, 1))
  end

  defp payload_currencies(payload) do
    currency_values =
      [
        payload["currency"],
        payload["currency_code"],
        payload["transaction_currency"],
        payload["settlement_currency"]
      ]
      |> Enum.filter(&present?/1)

    case normalize_codes(currency_values) do
      {:ok, codes} -> {:ok, Enum.uniq(codes)}
      {:error, value} -> {:error, "Canonical payload has invalid currency #{inspect(value)}"}
    end
  end

  defp validate_supported_currencies(
         %{"currencyCapabilities" => %{"currencies" => %{"mode" => "pass_through"}}},
         currencies
       ) do
    case normalize_codes(currencies) do
      {:ok, _codes} -> :ok
      {:error, value} -> {:error, "Unsupported connector currency #{inspect(value)}"}
    end
  end

  defp validate_supported_currencies(
         %{
           "currencyCapabilities" => %{
             "currencies" => %{"mode" => "allowlist", "values" => supported}
           }
         },
         currencies
       ) do
    case normalize_codes(currencies) do
      {:ok, normalized} ->
        case Enum.find(normalized, &(&1 not in supported)) do
          nil -> :ok
          currency -> {:error, "Connector does not support currency #{currency}"}
        end

      {:error, value} ->
        {:error, "Unsupported connector currency #{inspect(value)}"}
    end
  end

  defp validate_supported_currencies(_manifest, _currencies),
    do: {:error, "Connector currency capability declaration is invalid"}

  defp validate_tenant_payload_currencies(tenant, currencies) do
    capability = tenant_value(tenant, :currency_capability)
    functional_currency = tenant_value(tenant, :functional_currency)

    if capability == :single_currency do
      case Enum.find(currencies, &(&1 != functional_currency)) do
        nil -> :ok
        currency -> {:error, "Tenant single-currency capability does not allow #{currency}"}
      end
    else
      :ok
    end
  end

  defp validate_settlement_currency(
         %{"currencyCapabilities" => %{"settlementCurrency" => "not_available"}},
         %{"settlement_currency" => value}
       )
       when not is_nil(value) and value != "" do
    {:error, "Connector does not support settlement currency payloads"}
  end

  defp validate_settlement_currency(_manifest, _payload), do: :ok

  defp normalize_codes(values) do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
      case Currency.normalize_code(value) do
        {:ok, code} -> {:cont, {:ok, [code | acc]}}
        {:error, _error} -> {:halt, {:error, value}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end

  defp tenant_value(tenant, key) when is_map(tenant),
    do: Map.get(tenant, key) || Map.get(tenant, Atom.to_string(key))

  defp valid_country?(country) when is_binary(country),
    do: Regex.match?(~r/^[A-Z]{2}$/, country)

  defp valid_country?(_country), do: false
  defp present?(value), do: is_binary(value) and String.trim(value) != ""
  defp invalid(message), do: {:error, "Connector currencyCapabilities #{message}"}
end
