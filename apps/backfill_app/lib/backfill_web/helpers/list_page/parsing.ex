# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.Parsing do
  @moduledoc """
  Shared parsing helpers for list views and form handling.

  Consolidates duplicated parsing functions found across canonical LiveViews.

  ## Usage

      import BackfillWeb.Helpers.ListPage.Parsing
  """

  @doc """
  Parse a page number from URL params.

  Returns 1 for nil, empty string, or invalid values.

  ## Examples

      iex> parse_page(nil)
      1

      iex> parse_page("3")
      3

      iex> parse_page("0")
      1
  """
  @spec parse_page(String.t() | integer() | nil) :: pos_integer()
  def parse_page(nil), do: 1
  def parse_page(""), do: 1
  def parse_page(page) when is_integer(page) and page > 0, do: page
  def parse_page(page) when is_integer(page), do: 1

  def parse_page(page) when is_binary(page) do
    case Integer.parse(page) do
      {n, _} when n > 0 -> n
      _ -> 1
    end
  end

  @doc """
  Parse a complete finite Decimal, returning nil for empty/invalid values.
  Grouping separators, trailing text, floats, NaN, and infinity are rejected.

  ## Examples

      iex> parse_decimal("123.45")
      Decimal.new("123.45")

      iex> parse_decimal(nil)
      nil

      iex> parse_decimal("")
      nil
  """
  @spec parse_decimal(String.t() | Decimal.t() | integer() | nil) :: Decimal.t() | nil
  def parse_decimal(nil), do: nil
  def parse_decimal(""), do: nil

  def parse_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, ""} -> parse_decimal(decimal)
      _ -> nil
    end
  end

  def parse_decimal(%Decimal{} = value) do
    if Decimal.nan?(value) or Decimal.inf?(value), do: nil, else: value
  end

  def parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  def parse_decimal(_), do: nil

  @doc """
  Parse an ISO8601 date string, returning a Date.

  ## Options

  - `:as` - `:date` (default) or `:datetime` to wrap in a UTC DateTime

  ## Examples

      iex> parse_date("2024-01-15")
      ~D[2024-01-15]

      iex> parse_date("2024-01-15", as: :datetime)
      ~U[2024-01-15 00:00:00Z]

      iex> parse_date(nil)
      nil
  """
  @spec parse_date(String.t() | nil, keyword()) :: Date.t() | DateTime.t() | nil
  def parse_date(value, opts \\ [])

  def parse_date(nil, _opts), do: nil
  def parse_date("", _opts), do: nil

  def parse_date(value, opts) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        if Keyword.get(opts, :as) == :datetime do
          DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
        else
          date
        end

      _ ->
        nil
    end
  end

  @doc """
  Return nil for nil or empty strings, otherwise return the value.

  Useful for filtering blank form values.

  ## Examples

      iex> presence("hello")
      "hello"

      iex> presence("")
      nil

      iex> presence(nil)
      nil
  """
  @spec presence(String.t() | nil) :: String.t() | nil
  def presence(nil), do: nil
  def presence(""), do: nil
  def presence(value), do: value

  @doc """
  Format a date value for URL parameters.

  Returns nil for nil values, ISO8601 strings for Date structs,
  and passes through binary values unchanged.

  ## Examples

      iex> format_date_param(~D[2024-01-15])
      "2024-01-15"

      iex> format_date_param(nil)
      nil

      iex> format_date_param("2024-01-15")
      "2024-01-15"
  """
  @spec format_date_param(Date.t() | String.t() | nil) :: String.t() | nil
  def format_date_param(nil), do: nil
  def format_date_param(%Date{} = d), do: Date.to_iso8601(d)
  def format_date_param(value) when is_binary(value), do: value
end
