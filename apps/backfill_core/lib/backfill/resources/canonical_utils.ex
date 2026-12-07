# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.CanonicalUtils do
  @moduledoc """
  Shared helper functions for Ash Canonical Resources.
  """
  alias Ash.Changeset

  @doc """
  Applies changes to a changeset, forcing attributes. Handles nil document_number.
  """
  def apply_changes(changeset, attrs) do
    Enum.reduce(attrs, changeset, fn {field, value}, acc ->
      if is_nil(value) and field in [:document_number] do
        acc
      else
        Changeset.force_change_attribute(acc, field, value)
      end
    end)
  end

  @doc """
  Converts a map into a struct of the given module, mapping string keys to atom keys.
  """
  def to_struct(struct, module) when is_struct(struct, module), do: struct

  def to_struct(map, module) when is_map(map) do
    struct = struct(module)

    Enum.reduce(map, struct, fn {k, v}, acc ->
      key_atom = if is_binary(k), do: safe_atom(k), else: k

      if key_atom && Map.has_key?(acc, key_atom) do
        Map.put(acc, key_atom, v)
      else
        acc
      end
    end)
  end

  def to_struct(_, module), do: struct(module)

  @doc """
  Safely gets a field from a struct or map.
  """
  def get_field(data, field) when is_atom(field) do
    Map.get(data, field) || Map.get(data, Atom.to_string(field))
  end

  def get_field(data, field), do: Map.get(data, field)

  @doc """
  Converts a string to an existing atom, or returns nil if it doesn't exist.
  """
  def safe_atom(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> nil
  end

  @doc """
  Converts a DateTime, NaiveDateTime, or ISO8601 string to a Date.
  """
  def to_date(nil), do: nil
  def to_date(%DateTime{} = dt), do: DateTime.to_date(dt)
  def to_date(%NaiveDateTime{} = dt), do: NaiveDateTime.to_date(dt)
  def to_date(%Date{} = date), do: date

  def to_date(value) when is_binary(value) do
    # Try to parse ISO8601 datetime first, then date
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} ->
        DateTime.to_date(dt)

      {:error, _} ->
        case Date.from_iso8601(value) do
          {:ok, date} -> date
          {:error, _} -> nil
        end
    end
  end

  def to_date(_), do: nil

  @doc """
  Converts a DateTime, NaiveDateTime, Date, or ISO8601 string to a UTC DateTime.

  Dates are normalized to midnight UTC so source documents that only carry an
  accounting date still produce deterministic canonical version timestamps.
  """
  def to_datetime(nil), do: nil
  def to_datetime(%DateTime{} = datetime), do: datetime

  def to_datetime(%NaiveDateTime{} = datetime) do
    DateTime.from_naive!(datetime, "Etc/UTC")
  end

  def to_datetime(%Date{} = date), do: DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

  def to_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} ->
        datetime

      {:error, _reason} ->
        parse_naive_datetime_or_date(value)
    end
  end

  def to_datetime(_value), do: nil

  defp parse_naive_datetime_or_date(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, datetime} -> to_datetime(datetime)
      {:error, _reason} -> parse_date(value)
    end
  end

  defp parse_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> to_datetime(date)
      {:error, _reason} -> nil
    end
  end

  @doc """
  Converts various value types to Decimal, or returns nil.
  Handles Decimal, string, integer, and float values from connector transformers.
  """
  def to_decimal(nil), do: nil
  def to_decimal(%Decimal{} = d), do: d

  def to_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {d, _} -> d
      :error -> nil
    end
  end

  def to_decimal(value) when is_integer(value), do: Decimal.new(value)
  def to_decimal(value) when is_float(value), do: Decimal.from_float(value)
  def to_decimal(_), do: nil
end
