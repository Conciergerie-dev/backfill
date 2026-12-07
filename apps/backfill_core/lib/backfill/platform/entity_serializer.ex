# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.EntitySerializer do
  @moduledoc "Converts canonical document values to JSON-safe maps."

  alias Backfill.JsonEncoders

  @drop_keys [:__meta__, :__metadata__, :aggregates, :calculations]

  @doc "Converts an Ash record to a JSON-safe map."
  def to_map(record) do
    record
    |> JsonEncoders.to_json_safe(drop: @drop_keys)
    |> drop_non_json_values()
  end

  # Strip values that can't be JSON-encoded (references, pids, functions)
  # which may leak from Ash/Ecto internals.
  defp drop_non_json_values(map) when is_map(map) do
    map
    |> Enum.reject(fn {_k, v} -> is_reference(v) or is_pid(v) or is_function(v) end)
    |> Map.new(fn {k, v} -> {k, drop_non_json_values(v)} end)
  end

  defp drop_non_json_values(list) when is_list(list) do
    Enum.map(list, &drop_non_json_values/1)
  end

  defp drop_non_json_values(value), do: value
end
