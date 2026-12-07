# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Csv.TransformerUtils do
  @moduledoc """
  Shared utilities for CSV row-to-payload transformers.

  Provides common functions for:
  - Fetching values from CSV rows with mapping support
  - Parsing dates in various formats
  - Normalizing decimal values
  - Handling blank/nil conversions
  """

  @doc """
  Fetches a value from a CSV row using the provided mapping.

  Looks up the field in the mapping to find the column name,
  then retrieves that column's value from the row.
  Falls back to using the field name directly if not in mapping.
  Includes case-insensitive fallback if exact match fails.
  """
  def fetch_value(row, mapping, field) do
    column =
      Map.get(mapping, field) || Map.get(mapping, String.to_existing_atom(field), nil) || field

    # Normalize column name (trim whitespace)
    column = if is_binary(column), do: String.trim(column), else: column

    # Try exact match first
    case Map.get(row, column) do
      nil ->
        # Try case-insensitive and whitespace-normalized fallback
        normalized_get(row, column) |> blank_to_nil()

      value ->
        blank_to_nil(value)
    end
  rescue
    ArgumentError ->
      Map.get(row, field) |> blank_to_nil()
  end

  # Case-insensitive and whitespace-normalized map lookup
  defp normalized_get(map, key) when is_map(map) and is_binary(key) do
    normalized_key = key |> String.trim() |> String.downcase()

    Enum.find_value(map, fn {k, v} ->
      if is_binary(k) do
        normalized_k = k |> String.trim() |> String.downcase()
        if normalized_k == normalized_key, do: v
      end
    end)
  end

  defp normalized_get(_, _), do: nil

  @doc """
  Fetches a value with a default fallback.
  """
  def fetch_with_default(row, mapping, field, default) do
    fetch_value(row, mapping, field) || default
  end

  @doc """
  Fetches and parses a datetime value from a CSV row.

  Uses auto-detection by default. Set `date_format` option to override:
  - "auto" (default): Smart detection based on value structure
  - "iso8601": YYYY-MM-DD
  - "mdy": MM/DD/YYYY (US)
  - "dmy": DD/MM/YYYY (European)
  - "ymd": YYYY/MM/DD
  """
  def fetch_datetime(row, mapping, options, field) do
    case fetch_value(row, mapping, field) do
      nil ->
        nil

      value ->
        case Map.get(options, "date_format", "auto") do
          "auto" -> parse_datetime_auto(value)
          format -> parse_datetime(value, format)
        end
    end
  end

  @doc """
  Parses a datetime string in various formats.

  Supports ISO8601 and date-only formats with configurable
  component order (mdy, dmy, ymd). Use "auto" to auto-detect format.
  """
  def parse_datetime(value, _date_format) when not is_binary(value), do: nil

  def parse_datetime(value, date_format) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> parse_date_only(value, date_format)
    end
  end

  @doc """
  Auto-detects and parses a date string without requiring format specification.

  Detection logic:
  1. If already a DateTime or Date struct, use it directly
  2. Try ISO8601 first (YYYY-MM-DD or full datetime)
  3. For slash/dash separated dates (XX/XX/XXXX):
     - If first segment > 12: must be day → DMY
     - If second segment > 12: must be day → MDY
     - If year is first (4 digits): YMD
     - Otherwise: default to MDY (US format)
  """
  def parse_datetime_auto(nil), do: nil
  def parse_datetime_auto(%DateTime{} = dt), do: dt
  def parse_datetime_auto(%Date{} = date), do: to_datetime(date)
  def parse_datetime_auto(%NaiveDateTime{} = naive), do: DateTime.from_naive!(naive, "Etc/UTC")

  # Handle Excel date serial numbers (integer days since 1899-12-30)
  def parse_datetime_auto(value) when is_integer(value) and value > 0 and value < 3_000_000 do
    # Excel uses 1900 date system, but has a bug where it thinks 1900 was a leap year
    # So day 1 = 1900-01-01, day 60 = 1900-02-29 (doesn't exist), day 61 = 1900-03-01
    # For simplicity, we use the epoch approach: Excel day 1 = 1899-12-31
    excel_epoch = ~D[1899-12-30]

    case Date.add(excel_epoch, value) do
      date -> to_datetime(date)
    end
  rescue
    _ -> nil
  end

  # Handle float dates from XLSX (might have time component)
  def parse_datetime_auto(value) when is_float(value) and value > 0 and value < 3_000_000 do
    parse_datetime_auto(trunc(value))
  end

  def parse_datetime_auto(value) when is_binary(value) do
    value = String.trim(value)

    # Try ISO8601 datetime first
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} ->
        dt

      _ ->
        # Try ISO8601 date
        case Date.from_iso8601(value) do
          {:ok, date} ->
            to_datetime(date)

          _ ->
            # Check if it's a string representation of an Excel serial number
            # (SpreadsheetParser converts integers/floats to strings)
            case parse_excel_serial_string(value) do
              {:ok, serial} when serial > 0 and serial < 3_000_000 ->
                parse_datetime_auto(serial)

              _ ->
                # Parse slash/dash separated and auto-detect format
                parse_date_auto_detect(value)
            end
        end
    end
  end

  # Parse string that might be an Excel serial number
  # Handles both "45427" and "45427.0" formats
  defp parse_excel_serial_string(value) do
    case Integer.parse(value) do
      {serial, ""} ->
        {:ok, serial}

      {serial, "." <> decimal_part} ->
        # Check if it's a valid decimal part (e.g., ".0", ".5", ".123")
        # Must be all digits after the decimal
        if Regex.match?(~r/^\d+$/, decimal_part) do
          {:ok, serial}
        else
          :error
        end

      _ ->
        # Either parse failed or remainder isn't a decimal (e.g., "/08/2024")
        :error
    end
  end

  defp parse_date_auto_detect(value) do
    parts =
      value
      |> String.split(~r{[/-]}, trim: true)
      |> Enum.map(&to_int/1)

    case parts do
      [a, b, c] when a > 1000 ->
        # Year first: YMD (2024/05/08)
        make_datetime(a, b, c)

      [a, b, c] when c > 1000 ->
        # Four-digit year last, determine MDY vs DMY
        cond do
          # DMY: day > 12
          a > 12 -> make_datetime(c, b, a)
          # MDY: day > 12
          b > 12 -> make_datetime(c, a, b)
          # Ambiguous, default MDY
          true -> make_datetime(c, a, b)
        end

      [a, b, c] when c >= 0 and c <= 99 and a <= 31 and b <= 31 ->
        # Two-digit year at end (05/08/24) - both a and b look like month/day
        year = if c >= 50, do: 1900 + c, else: 2000 + c

        cond do
          # DMY: day > 12
          a > 12 -> make_datetime(year, b, a)
          # MDY: day > 12
          b > 12 -> make_datetime(year, a, b)
          # Ambiguous, default MDY
          true -> make_datetime(year, a, b)
        end

      _ ->
        nil
    end
  end

  defp make_datetime(year, month, day) do
    with {:ok, date} <- Date.new(year, month, day),
         {:ok, naive} <- NaiveDateTime.new(date, ~T[00:00:00]),
         {:ok, dt} <- DateTime.from_naive(naive, "Etc/UTC") do
      dt
    else
      _ -> nil
    end
  end

  defp to_datetime(%Date{} = date) do
    with {:ok, naive} <- NaiveDateTime.new(date, ~T[00:00:00]),
         {:ok, dt} <- DateTime.from_naive(naive, "Etc/UTC") do
      dt
    else
      _ -> nil
    end
  end

  @doc """
  Normalizes a decimal string based on the decimal separator option.

  Handles European (comma) vs US (dot) decimal separators.
  """
  def normalize_decimal(nil, _options), do: nil

  def normalize_decimal(value, options) when is_binary(value) do
    decimal_separator = Map.get(options, "decimal_separator", "dot")

    case decimal_separator do
      "comma" -> value |> String.replace(".", "") |> String.replace(",", ".")
      _ -> String.replace(value, ",", "")
    end
  end

  def normalize_decimal(other, _options), do: other

  @doc """
  Parses a string to Decimal, returning a default on failure.
  """
  def parse_decimal(nil), do: Decimal.new("0")

  def parse_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {d, _rest} -> d
      :error -> Decimal.new("0")
    end
  end

  def parse_decimal(_), do: Decimal.new("0")

  @doc """
  Converts blank strings and nil to nil.
  """
  def blank_to_nil(nil), do: nil
  def blank_to_nil(""), do: nil

  def blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  def blank_to_nil(value), do: value

  @doc """
  Parses an integer from a string, returning 0 on failure.
  """
  def to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {i, _} -> i
      :error -> 0
    end
  end

  @doc """
  Removes nil and empty map values from a payload map.
  """
  def compact_payload(payload) when is_map(payload) do
    payload
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == %{} end)
    |> Map.new()
  end

  @doc """
  Finds the first non-nil value from a list of rows using the given function.
  """
  def first_present(rows, fun) do
    Enum.find_value(rows, fn item ->
      case fun.(item) do
        nil -> false
        value -> value
      end
    end)
  end

  # Private helpers

  defp parse_date_only(value, date_format) do
    parts =
      value
      |> String.trim()
      |> String.split(~r{[/-]}, trim: true)

    with {:ok, date} <- parse_date_parts(date_format, parts),
         {:ok, naive} <- NaiveDateTime.new(date, ~T[00:00:00]),
         {:ok, dt} <- DateTime.from_naive(naive, "Etc/UTC") do
      dt
    else
      _ -> nil
    end
  end

  defp parse_date_parts(date_format, parts) do
    case {date_format, parts} do
      {"mdy", [m, d, y]} -> Date.new(normalize_year(y), to_int(m), to_int(d))
      {"dmy", [d, m, y]} -> Date.new(normalize_year(y), to_int(m), to_int(d))
      {"ymd", [y, m, d]} -> Date.new(normalize_year(y), to_int(m), to_int(d))
      {"iso8601", [y, m, d]} -> Date.new(to_int(y), to_int(m), to_int(d))
      _ -> {:error, :invalid_date}
    end
  end

  defp normalize_year(y) when is_binary(y) do
    year = to_int(y)
    if year < 100, do: 2000 + year, else: year
  end
end
