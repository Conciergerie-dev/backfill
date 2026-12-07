# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.Currency do
  @moduledoc """
  Authoritative ISO 4217 currency facade for accounting and provider boundaries.

  Exchange rates are quoted as functional-currency units for one transaction-currency
  unit. Amount rounding uses half-even and ISO minor-unit exponents. Cash rounding is a
  separate concern and is intentionally not represented here.
  """

  alias Backfill.Money.CurrencyError

  @rounding_mode :half_even

  @type code :: String.t()

  @spec normalize_code(term()) :: {:ok, code()} | {:error, CurrencyError.t()}
  def normalize_code(value) when is_binary(value) do
    code = value |> String.trim() |> String.upcase()

    if Regex.match?(~r/^[A-Z]{3}$/, code) do
      case Money.Currency.currency_for_code(code) do
        {:ok, %{iso_digits: digits}} when is_integer(digits) -> {:ok, code}
        {:ok, _currency} -> missing_exponent(value)
        _ -> invalid_currency(value)
      end
    else
      invalid_currency(value)
    end
  end

  def normalize_code(nil),
    do: {:error, CurrencyError.exception(reason: :missing_currency, value: nil)}

  def normalize_code(value), do: invalid_currency(value)

  @spec normalize_code!(term()) :: code()
  def normalize_code!(value) do
    case normalize_code(value) do
      {:ok, code} -> code
      {:error, error} -> raise error
    end
  end

  @spec exponent(term()) :: {:ok, non_neg_integer()} | {:error, CurrencyError.t()}
  def exponent(value) do
    with {:ok, code} <- normalize_code(value),
         {:ok, %{iso_digits: digits}} <- Money.Currency.currency_for_code(code) do
      {:ok, digits}
    end
  end

  @spec exponent!(term()) :: non_neg_integer()
  def exponent!(value) do
    case exponent(value) do
      {:ok, exponent} -> exponent
      {:error, error} -> raise error
    end
  end

  @spec round(Decimal.t() | integer() | String.t(), term()) ::
          {:ok, Decimal.t()} | {:error, CurrencyError.t()}
  def round(amount, currency) do
    with {:ok, decimal} <- decimal(amount),
         {:ok, exponent} <- exponent(currency) do
      {:ok, Decimal.round(decimal, exponent, @rounding_mode)}
    end
  end

  @spec round!(Decimal.t() | integer() | String.t(), term()) :: Decimal.t()
  def round!(amount, currency) do
    case round(amount, currency) do
      {:ok, decimal} -> decimal
      {:error, error} -> raise error
    end
  end

  @spec major_units_to_minor(Decimal.t() | integer() | String.t(), term()) ::
          {:ok, integer()} | {:error, CurrencyError.t()}
  def major_units_to_minor(amount, currency) do
    with {:ok, rounded} <- round(amount, currency),
         {:ok, exponent} <- exponent(currency) do
      minor_units =
        rounded
        |> Decimal.mult(Decimal.new(1, 1, exponent))
        |> Decimal.to_integer()

      {:ok, minor_units}
    end
  end

  @spec major_units_to_minor!(Decimal.t() | integer() | String.t(), term()) :: integer()
  def major_units_to_minor!(amount, currency) do
    case major_units_to_minor(amount, currency) do
      {:ok, minor_units} -> minor_units
      {:error, error} -> raise error
    end
  end

  @spec minor_units_to_major(integer(), term()) ::
          {:ok, Decimal.t()} | {:error, CurrencyError.t()}
  def minor_units_to_major(minor_units, currency) when is_integer(minor_units) do
    with {:ok, exponent} <- exponent(currency) do
      {:ok, Decimal.mult(Decimal.new(minor_units), Decimal.new(1, 1, -exponent))}
    end
  end

  def minor_units_to_major(value, _currency) do
    {:error, CurrencyError.exception(reason: :invalid_minor_units, value: value)}
  end

  @spec minor_units_to_major!(integer(), term()) :: Decimal.t()
  def minor_units_to_major!(minor_units, currency) do
    case minor_units_to_major(minor_units, currency) do
      {:ok, amount} -> amount
      {:error, error} -> raise error
    end
  end

  @spec codes() :: [code()]
  def codes do
    Money.known_currencies()
    |> Enum.filter(fn code ->
      match?(
        {:ok, %{iso_digits: digits}} when is_integer(digits),
        Money.Currency.currency_for_code(code)
      )
    end)
    |> Enum.map(&Atom.to_string/1)
    |> Enum.sort()
  end

  @spec options() :: [{code(), code()}]
  def options, do: Enum.map(codes(), &{&1, &1})

  @doc """
  Returns document currency choices for the tenant's currency capability.

  Single-currency tenants may create documents only in their functional currency.
  A retained historical value is appended even when it is no longer selectable for
  new documents so editors never silently relabel existing data.
  """
  @spec options(map(), term()) :: [{String.t(), String.t()}]
  def options(%{functional_currency: functional, currency_capability: capability}, historical) do
    functional = normalize_code!(functional)

    allowed =
      if capability == :single_currency do
        [functional]
      else
        codes()
      end

    historical =
      case historical do
        value when is_binary(value) and value != "" -> value |> String.trim() |> String.upcase()
        _value -> nil
      end

    allowed
    |> then(fn values -> if historical, do: values ++ [historical], else: values end)
    |> Enum.uniq()
    |> Enum.map(fn code ->
      label = if code in allowed, do: code, else: "#{code} (historical)"
      {label, code}
    end)
  end

  defp decimal(%Decimal{} = amount) do
    if Decimal.nan?(amount) or Decimal.inf?(amount),
      do: invalid_amount(amount),
      else: {:ok, amount}
  end

  defp decimal(amount) when is_integer(amount), do: {:ok, Decimal.new(amount)}

  defp decimal(amount) when is_binary(amount) do
    case Decimal.parse(String.trim(amount)) do
      {decimal, ""} -> decimal(decimal)
      _ -> invalid_amount(amount)
    end
  end

  defp decimal(amount), do: invalid_amount(amount)

  defp invalid_currency(value),
    do:
      tap({:error, CurrencyError.exception(reason: :invalid_currency, value: value)}, fn _ ->
        Backfill.Telemetry.currency_event(:unknown_currency, %{value: inspect(value)})
        Backfill.Telemetry.currency_event(:currency_coercion_prevented, %{value: inspect(value)})
      end)

  defp missing_exponent(value),
    do:
      tap({:error, CurrencyError.exception(reason: :missing_exponent, value: value)}, fn _ ->
        Backfill.Telemetry.currency_event(:missing_exponent, %{value: inspect(value)})
      end)

  defp invalid_amount(value),
    do: {:error, CurrencyError.exception(reason: :invalid_amount, value: value)}
end
