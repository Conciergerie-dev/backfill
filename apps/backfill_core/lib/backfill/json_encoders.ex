# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.JsonEncoders do
  @moduledoc """
  Custom Jason.Encoder implementations and utilities for JSON serialization.

  This module provides:
  - Jason.Encoder implementations for structs that don't natively support JSON encoding
  - Utility functions for converting complex Elixir structures to JSON-safe values

  ## Deep Conversion

  Use `to_json_safe/1` to recursively convert Elixir structures to JSON-safe values:

      iex> JsonEncoders.to_json_safe(%{date: ~D[2025-01-22], amount: Decimal.new("10.00")})
      %{date: "2025-01-22", amount: "10.00"}
  """

  @doc """
  Converts Elixir structures to JSON-safe values recursively.

  Handles:
  - DateTime, NaiveDateTime, Date, Time → ISO8601 strings
  - Decimal → strings
  - Tuples → lists
  - Ash.NotLoaded → nil
  - Structs → maps (converted recursively)
  - Lists → lists (converted recursively)
  - Maps → maps (converted recursively)

  ## Options

  - `:drop` - list of keys to drop from struct/map conversions (default: `[:__meta__]`)

  ## Examples

      iex> to_json_safe(%{date: ~D[2025-01-22]})
      %{date: "2025-01-22"}

      iex> to_json_safe(some_ash_resource, drop: [:__meta__, :tenant, :aggregates])
      %{id: "...", ...}
  """
  def to_json_safe(value, opts \\ [])

  def to_json_safe(%Ash.NotLoaded{}, _opts), do: nil
  def to_json_safe(%DateTime{} = dt, _opts), do: DateTime.to_iso8601(dt)
  def to_json_safe(%NaiveDateTime{} = dt, _opts), do: NaiveDateTime.to_iso8601(dt)
  def to_json_safe(%Date{} = d, _opts), do: Date.to_iso8601(d)
  def to_json_safe(%Time{} = t, _opts), do: Time.to_iso8601(t)
  def to_json_safe(%Decimal{} = d, _opts), do: Decimal.to_string(d)

  def to_json_safe(tuple, opts) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> to_json_safe(opts)
  end

  def to_json_safe(list, opts) when is_list(list) do
    Enum.map(list, &to_json_safe(&1, opts))
  end

  def to_json_safe(%{__struct__: _} = struct, opts) do
    drop_keys = Keyword.get(opts, :drop, [:__meta__])

    struct
    |> Map.from_struct()
    |> Map.drop(drop_keys)
    |> to_json_safe(opts)
  end

  def to_json_safe(map, opts) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, to_json_safe(v, opts)} end)
  end

  def to_json_safe(value, _opts), do: value
end

# Splode.Stacktrace - used by Ash errors
defimpl Jason.Encoder, for: Splode.Stacktrace do
  def encode(_stacktrace, opts) do
    Jason.Encoder.encode("[stacktrace]", opts)
  end
end

# Ash error types - convert to readable maps
defimpl Jason.Encoder, for: Ash.Error.Changes.InvalidAttribute do
  def encode(error, opts) do
    %{
      "type" => "invalid_attribute",
      "field" => error.field,
      "message" => error.message,
      "value" => inspect(error.value, limit: 100)
    }
    |> Jason.Encoder.encode(opts)
  end
end

defimpl Jason.Encoder, for: Ash.Error.Invalid do
  def encode(error, opts) do
    %{
      "type" => "invalid",
      "errors" => Enum.map(error.errors, &inspect(&1, limit: 200))
    }
    |> Jason.Encoder.encode(opts)
  end
end

defimpl Jason.Encoder, for: Ash.Error.Unknown do
  def encode(error, opts) do
    %{
      "type" => "unknown",
      "errors" => Enum.map(error.errors, &inspect(&1, limit: 200))
    }
    |> Jason.Encoder.encode(opts)
  end
end

defimpl Jason.Encoder, for: Ash.Error.Unknown.UnknownError do
  def encode(error, opts) do
    %{
      "type" => "unknown_error",
      "error" => inspect(error.error, limit: 500)
    }
    |> Jason.Encoder.encode(opts)
  end
end
