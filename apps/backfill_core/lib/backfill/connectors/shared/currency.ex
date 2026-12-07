# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.Currency do
  @moduledoc """
  Shared currency conversion helpers for all connectors.

  Provider minor-unit conversions delegate to `Backfill.Money.Currency`. Major-unit
  parsing preserves input precision; accounting boundaries perform currency-aware
  rounding after quantity and price calculations are complete.

  ## Usage

      alias Backfill.Connectors.Shared.Currency

      # Convert arbitrary input
      Currency.to_decimal(10.5)        # => Decimal.from_float(10.5)
      Currency.to_decimal("10.50")     # => Decimal.new("10.50")
  """

  alias Backfill.Money.Currency, as: MoneyCurrency

  @doc """
  Convert arbitrary numeric input to Decimal without premature currency rounding.

  Handles integers, floats, strings, and Decimal values.
  ## Examples

      iex> Currency.to_decimal(10.5)
      Decimal.new("10.50")

      iex> Currency.to_decimal("10.50")
      Decimal.new("10.50")

      iex> Currency.to_decimal(1000)
      Decimal.new("1000.00")

      iex> Currency.to_decimal(nil)
      nil
  """
  def to_decimal(nil), do: nil
  def to_decimal(%Decimal{} = dec), do: dec

  def to_decimal(int) when is_integer(int) do
    int
    |> Decimal.new()
  end

  def to_decimal(float) when is_float(float) do
    float
    |> Decimal.from_float()
  end

  def to_decimal(str) when is_binary(str) do
    case Decimal.parse(str) do
      {dec, ""} -> dec
      {dec, _} -> dec
      :error -> nil
    end
  rescue
    _ -> nil
  end

  def to_decimal(_), do: nil

  @doc "Converts an integer provider amount from ISO minor units to major units."
  def minor_units_to_decimal(nil, _currency), do: nil

  def minor_units_to_decimal(minor_units, currency) when is_integer(minor_units) do
    case MoneyCurrency.minor_units_to_major(minor_units, currency) do
      {:ok, amount} -> amount
      {:error, _error} -> nil
    end
  end

  def minor_units_to_decimal(_, _currency), do: nil

  @doc """
  Convert float to Decimal without premature currency rounding.

  Explicitly handles float conversion to avoid floating-point precision issues.

  ## Examples

      iex> Currency.float_to_decimal(10.555)
      Decimal.new("10.56")

      iex> Currency.float_to_decimal(nil)
      nil
  """
  def float_to_decimal(nil), do: nil

  def float_to_decimal(value) when is_float(value) do
    value
    |> Decimal.from_float()
  end

  def float_to_decimal(value) when is_integer(value) do
    value
    |> Decimal.new()
  end

  def float_to_decimal(_), do: nil

  @doc """
  Safely add two decimal values, treating nil as zero.

  ## Examples

      iex> Currency.safe_add(Decimal.new("10.00"), Decimal.new("5.00"))
      Decimal.new("15.00")

      iex> Currency.safe_add(Decimal.new("10.00"), nil)
      Decimal.new("10.00")
  """
  def safe_add(nil, nil), do: Decimal.new(0)
  def safe_add(a, nil), do: a
  def safe_add(nil, b), do: b
  def safe_add(a, b), do: Decimal.add(a, b)

  @doc """
  Sum a list of decimal values, treating nil as zero.

  ## Examples

      iex> Currency.sum_decimals([Decimal.new("10.00"), Decimal.new("5.00"), nil])
      Decimal.new("15.00")
  """
  def sum_decimals(decimals) when is_list(decimals) do
    decimals
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end
end
