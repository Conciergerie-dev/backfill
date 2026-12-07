# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Types do
  @moduledoc """
  Shared type coercion for the contracts layer.

  Provides parsing (raw → typed) and serialization (typed → string) for all
  field types used in contracts. Called by the generated `parse/2`, `extract/2`,
  `to_csv_row/1`, and `from_csv_row/2` functions in each contract module.
  """

  @uuid_string ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

  # ── Parsing (raw values → typed) ──────────────────────────────────────

  @doc """
  Parses a raw value into the expected type.

  Returns `{:ok, value}` or `{:error, reason}`.
  """
  def parse(value, type, opts \\ [])

  def parse(nil, _type, _opts), do: {:ok, nil}
  def parse("", _type, _opts), do: {:ok, nil}

  def parse(value, :string, _opts) when is_binary(value) do
    case String.trim(value) do
      "" -> {:ok, nil}
      trimmed -> {:ok, trimmed}
    end
  end

  def parse(value, :string, _opts), do: {:ok, to_string(value)}

  def parse(value, :uuid, _opts) do
    parse_uuid(value)
  end

  def parse(value, :decimal, _opts) do
    parse_decimal(value)
  end

  def parse(value, :integer, _opts) do
    parse_integer(value)
  end

  def parse(value, :boolean, _opts) do
    parse_boolean(value)
  end

  def parse(value, :date, _opts) do
    parse_date(value)
  end

  def parse(value, :datetime, _opts) do
    parse_datetime(value)
  end

  def parse(value, :map, _opts) do
    parse_map(value)
  end

  def parse(value, {:object, fields}, _opts) do
    parse_object(value, fields)
  end

  def parse(value, {:array, _inner}, _opts) do
    parse_array(value)
  end

  # ── Serialization (typed values → strings) ────────────────────────────

  @doc """
  Serializes a typed value to a string for CSV cells or JSON.
  """
  def serialize(nil), do: nil

  def serialize(%Decimal{} = d), do: Decimal.to_string(d)

  def serialize(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  def serialize(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt)

  def serialize(%Date{} = d), do: Date.to_iso8601(d)

  def serialize(value) when is_map(value), do: Jason.encode!(value)

  def serialize(value) when is_list(value), do: Jason.encode!(value)

  def serialize(true), do: "true"
  def serialize(false), do: "false"

  def serialize(value) when is_integer(value), do: Integer.to_string(value)

  def serialize(value) when is_binary(value), do: value

  def serialize(value), do: to_string(value)

  # ── Type-specific parsers ─────────────────────────────────────────────

  defp parse_uuid(value) when is_binary(value) do
    uuid = String.trim(value)

    if Regex.match?(@uuid_string, uuid) do
      {:ok, String.downcase(uuid)}
    else
      {:error, "invalid uuid: #{value}"}
    end
  end

  defp parse_uuid(_value), do: {:error, "invalid uuid"}

  @doc """
  Parses a value into a Decimal.

  Handles strings with currency symbols, parentheses (negative), commas.
  Passes through existing Decimal structs.
  """
  def parse_decimal(%Decimal{} = d), do: {:ok, d}

  def parse_decimal(value) when is_integer(value) do
    {:ok, Decimal.new(value)}
  end

  def parse_decimal(value) when is_float(value) do
    {:ok, Decimal.from_float(value)}
  end

  def parse_decimal(value) when is_binary(value) do
    cleaned =
      value
      |> String.trim()
      |> String.replace(~r/[$€£¥]/, "")
      |> String.replace(",", "")
      |> handle_parentheses()

    case cleaned do
      "" ->
        {:ok, nil}

      str ->
        case Decimal.parse(str) do
          {d, _rest} -> {:ok, d}
          :error -> {:error, "invalid decimal: #{value}"}
        end
    end
  end

  def parse_decimal(_value), do: {:error, "invalid decimal"}

  defp handle_parentheses(str) do
    if String.starts_with?(str, "(") and String.ends_with?(str, ")") do
      "-" <> String.slice(str, 1..-2//1)
    else
      str
    end
  end

  @doc """
  Parses a value into a DateTime.

  Handles ISO 8601 strings, Date structs, NaiveDateTime structs, and
  common date formats. Delegates complex format detection to TransformerUtils.
  """
  def parse_datetime(%DateTime{} = dt), do: {:ok, dt}
  def parse_datetime(%NaiveDateTime{} = ndt), do: {:ok, DateTime.from_naive!(ndt, "Etc/UTC")}
  def parse_datetime(%Date{} = d), do: {:ok, date_to_datetime(d)}

  def parse_datetime(value) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      {:ok, nil}
    else
      case DateTime.from_iso8601(value) do
        {:ok, dt, _offset} ->
          {:ok, dt}

        _ ->
          case Date.from_iso8601(value) do
            {:ok, date} ->
              {:ok, date_to_datetime(date)}

            _ ->
              # Fall back to auto-detection for non-standard formats
              case Backfill.Connectors.Csv.TransformerUtils.parse_datetime_auto(value) do
                nil -> {:error, "invalid datetime: #{value}"}
                dt -> {:ok, dt}
              end
          end
      end
    end
  end

  def parse_datetime(_value), do: {:error, "invalid datetime"}

  @doc """
  Parses a value into a Date.
  """
  def parse_date(%Date{} = d), do: {:ok, d}
  def parse_date(%DateTime{} = dt), do: {:ok, DateTime.to_date(dt)}

  def parse_date(value) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      {:ok, nil}
    else
      case Date.from_iso8601(value) do
        {:ok, date} ->
          {:ok, date}

        _ ->
          # Try parsing as datetime, then extract date
          case parse_datetime(value) do
            {:ok, nil} -> {:ok, nil}
            {:ok, dt} -> {:ok, DateTime.to_date(dt)}
            {:error, _} -> {:error, "invalid date: #{value}"}
          end
      end
    end
  end

  def parse_date(_value), do: {:error, "invalid date"}

  @doc """
  Parses a value into a boolean.
  """
  def parse_boolean(value) when is_boolean(value), do: {:ok, value}

  def parse_boolean(value) when is_binary(value) do
    case String.downcase(String.trim(value)) do
      v when v in ["true", "1", "yes", "y"] -> {:ok, true}
      v when v in ["false", "0", "no", "n", ""] -> {:ok, false}
      _ -> {:error, "invalid boolean: #{value}"}
    end
  end

  def parse_boolean(1), do: {:ok, true}
  def parse_boolean(0), do: {:ok, false}
  def parse_boolean(_value), do: {:error, "invalid boolean"}

  @doc """
  Parses a value into a map.

  Accepts maps directly or JSON strings.
  """
  def parse_map(value) when is_map(value), do: {:ok, value}

  def parse_map(value) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      {:ok, nil}
    else
      case Jason.decode(value) do
        {:ok, map} when is_map(map) -> {:ok, map}
        {:ok, _other} -> {:error, "expected JSON object, got: #{value}"}
        {:error, _} -> {:error, "invalid JSON: #{value}"}
      end
    end
  end

  def parse_map(_value), do: {:error, "invalid map"}

  @doc """
  Parses a value into an object-typed contract field.

  Object contract types are intentionally treated as opaque maps here. This
  parser normalizes the outer JSON object but does not recurse into nested
  field definitions yet; callers that need nested contract enforcement should
  validate against the generated JSON Schema.
  """
  def parse_object(value, _fields), do: parse_map(value)

  @doc """
  Parses a value into a list.

  Accepts lists directly or JSON strings.
  """
  def parse_array(value) when is_list(value), do: {:ok, value}

  def parse_array(value) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      {:ok, nil}
    else
      case Jason.decode(value) do
        {:ok, list} when is_list(list) -> {:ok, list}
        {:ok, _other} -> {:error, "expected JSON array, got: #{value}"}
        {:error, _} -> {:error, "invalid JSON: #{value}"}
      end
    end
  end

  def parse_array(_value), do: {:error, "invalid array"}

  @doc """
  Parses a value into an integer.
  """
  def parse_integer(value) when is_integer(value), do: {:ok, value}

  def parse_integer(value) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      {:ok, nil}
    else
      case Integer.parse(value) do
        {i, _rest} -> {:ok, i}
        :error -> {:error, "invalid integer: #{value}"}
      end
    end
  end

  def parse_integer(value) when is_float(value), do: {:ok, trunc(value)}
  def parse_integer(_value), do: {:error, "invalid integer"}

  # ── Helpers ───────────────────────────────────────────────────────────

  defp date_to_datetime(%Date{} = date) do
    {:ok, naive} = NaiveDateTime.new(date, ~T[00:00:00])
    DateTime.from_naive!(naive, "Etc/UTC")
  end
end
