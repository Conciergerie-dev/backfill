# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.PubsubSubscribeWithoutConnected do
  @moduledoc """
  BF015: Flags `PubSub.subscribe` in `mount/3` that isn't inside a positive
  `connected?(socket)` guard block.

  Subscribing to PubSub in the disconnected mount causes duplicate subscriptions
  (once on initial static render, once on WebSocket connect). Wrap subscribe
  calls in `if connected?(socket) do ... end`.

  Uses indentation-based block tracking to determine whether a subscribe call
  is inside a `connected?` guard.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @impl true
  def id, do: "BF015"

  @impl true
  def description, do: "PubSub.subscribe in mount without connected?(socket) guard"

  @impl true
  def severity, do: :error

  @subscribe_pattern ~r/PubSub\.subscribe/

  @impl true
  def check(file, contents) do
    if live_view_file?(file) do
      contents
      |> raw_code_lines()
      |> Rule.chunk_by_function()
      |> Enum.filter(&mount_chunk?/1)
      |> Enum.flat_map(&check_mount_chunk(file, &1))
    else
      []
    end
  end

  defp live_view_file?(path) do
    String.contains?(path, "/live/") and String.ends_with?(path, ".ex")
  end

  defp mount_chunk?(chunk) do
    Enum.any?(chunk, fn {line, _} ->
      trimmed = String.trim_leading(line)
      Regex.match?(~r/^\s*def\s+mount\b/, trimmed)
    end)
  end

  defp check_mount_chunk(file, chunk) do
    {findings, _guarded, _indent} =
      Enum.reduce(chunk, {[], false, nil}, fn {raw_line, line_num},
                                              {acc, guarded, connected_indent} ->
        indent = indent_level(raw_line)
        trimmed = String.trim_leading(raw_line)

        cond do
          positive_connected_guard?(trimmed) ->
            {acc, true, indent}

          guarded and indent <= connected_indent and
              (String.starts_with?(trimmed, "end") or String.starts_with?(trimmed, "else")) ->
            {acc, false, nil}

          not guarded and Regex.match?(@subscribe_pattern, trimmed) ->
            finding = %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: line_num,
              message: "PubSub.subscribe in mount without connected?(socket) guard",
              suggestion:
                "Wrap in `if connected?(socket) do ... end` to avoid duplicate subscriptions"
            }

            {[finding | acc], guarded, connected_indent}

          true ->
            {acc, guarded, connected_indent}
        end
      end)

    Enum.reverse(findings)
  end

  defp positive_connected_guard?(trimmed) do
    Regex.match?(~r/connected\?\(socket\)/, trimmed) and
      not Regex.match?(~r/(unless\s|if\s+(not\s+|!)).*connected\?\(socket\)/, trimmed)
  end

  defp indent_level(line) do
    byte_size(line) - byte_size(String.trim_leading(line))
  end

  # Returns {raw_line, line_number} tuples with comments/docs filtered out
  # but indentation preserved (unlike Rule.code_lines which trims).
  defp raw_code_lines(contents) do
    {result, _in_doc} =
      contents
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce({[], false}, fn {line, num}, {acc, in_doc} ->
        trimmed = String.trim_leading(line)

        cond do
          String.starts_with?(trimmed, "#") ->
            {acc, in_doc}

          in_doc ->
            closing = String.trim(trimmed) == ~s(""")
            {acc, not closing}

          Regex.match?(~r/^@(moduledoc|doc)\s+\"\"\"/, trimmed) ->
            {acc, true}

          true ->
            {[{line, num} | acc], false}
        end
      end)

    Enum.reverse(result)
  end
end
