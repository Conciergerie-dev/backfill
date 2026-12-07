# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Utils do
  @moduledoc """
  Common utility functions for connectors and transformers.
  """

  alias Decimal, as: D

  @doc """
  Converts a Unix timestamp (integer) or ISO8601 string to a DateTime struct.
  Returns nil if the input is nil or invalid.
  """
  @spec from_timestamp(integer() | String.t() | nil) :: DateTime.t() | nil
  def from_timestamp(nil), do: nil
  def from_timestamp(ts) when is_integer(ts), do: DateTime.from_unix!(ts)

  def from_timestamp(ts) when is_binary(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _offset} -> dt
      {:error, _} -> nil
    end
  end

  def from_timestamp(_), do: nil

  @doc """
  Converts a cents/minor-unit value (integer or string) to a Decimal.
  Defaults to 0 if nil or invalid.

  ## Examples
      iex> cents_to_decimal(1000)
      #Decimal<10.00>
      
      iex> cents_to_decimal("500")
      #Decimal<5.00>
  """
  @spec cents_to_decimal(integer() | String.t() | nil) :: Decimal.t()
  def cents_to_decimal(nil), do: D.new(0)

  def cents_to_decimal(cents) when is_integer(cents) do
    D.div(D.new(cents), D.new(100))
  end

  def cents_to_decimal(cents) when is_binary(cents) do
    case Integer.parse(cents) do
      {int, _remainder} -> cents_to_decimal(int)
      :error -> D.new(0)
    end
  end

  def cents_to_decimal(_), do: D.new(0)

  @doc """
  Converts various representations of boolean values to actual booleans.
  Handles string "true"/"false" from form submissions and JSONB storage.

  ## Examples

      iex> to_boolean(true)
      true

      iex> to_boolean("true")
      true

      iex> to_boolean("false")
      false

      iex> to_boolean(nil)
      false
  """
  @spec to_boolean(any()) :: boolean()
  def to_boolean(true), do: true
  def to_boolean(false), do: false
  def to_boolean("true"), do: true
  def to_boolean("false"), do: false
  def to_boolean(_), do: false
end
