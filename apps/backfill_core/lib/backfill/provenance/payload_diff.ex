# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.PayloadDiff do
  @moduledoc "Deterministic field and keyed-line changes for canonical mutation codecs."

  def changed_paths(current, base, prefix) do
    current
    |> Map.keys()
    |> Kernel.++(Map.keys(base))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn key ->
      current_value = Map.get(current, key, :__missing__)
      base_value = Map.get(base, key, :__missing__)

      if current_value == base_value do
        []
      else
        [
          %{
            "operation" => if(current_value == :__missing__, do: "remove", else: "set"),
            "path" => "#{prefix}/#{escape_pointer(key)}"
          }
        ]
      end
    end)
  end

  def line_changes(current_lines, base_lines) do
    current = Map.new(current_lines, &{Map.fetch!(&1, "line_key"), &1})
    base = Map.new(base_lines, &{Map.fetch!(&1, "line_key"), &1})

    current
    |> Map.keys()
    |> Kernel.++(Map.keys(base))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(&line_change(&1, Map.get(base, &1), Map.get(current, &1)))
  end

  defp line_change(line_key, nil, line),
    do: [%{"line_key" => line_key, "operation" => "add", "paths" => line_paths(line)}]

  defp line_change(line_key, _base_line, nil),
    do: [%{"line_key" => line_key, "operation" => "remove", "paths" => []}]

  defp line_change(line_key, base_line, line) do
    paths =
      line
      |> Map.drop(["line_key"])
      |> changed_paths(Map.drop(base_line, ["line_key"]), "/lines/#{escape_pointer(line_key)}")

    if paths == [],
      do: [],
      else: [%{"line_key" => line_key, "operation" => "update", "paths" => paths}]
  end

  defp line_paths(line) do
    line
    |> Map.drop(["line_key"])
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(fn field ->
      %{
        "operation" => "set",
        "path" =>
          "/lines/#{escape_pointer(Map.fetch!(line, "line_key"))}/#{escape_pointer(field)}"
      }
    end)
  end

  def escape_pointer(value) do
    value
    |> to_string()
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end
end
