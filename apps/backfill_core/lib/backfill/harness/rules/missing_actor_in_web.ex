# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.MissingActorInWeb do
  @moduledoc """
  BF002: Flags Ash mutation calls in web-layer code that lack an `actor:` option.

  Warning severity because multi-line pipelines and helper indirection
  cause false positives.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.Finding

  @impl true
  def id, do: "BF002"

  @impl true
  def description, do: "Ash mutation in web layer without actor:"

  @impl true
  def severity, do: :warning

  @mutation_pattern ~r/Ash\.(create|update|destroy|bulk_create|bulk_update|bulk_destroy)!?\(/

  @impl true
  def check(file, contents) do
    lines = String.split(contents, "\n")

    lines
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _num} ->
      trimmed = String.trim_leading(line)

      not String.starts_with?(trimmed, "#") and
        Regex.match?(@mutation_pattern, line)
    end)
    |> Enum.reject(fn {_line, num} ->
      window = context_window(lines, num, 15)
      String.contains?(window, "actor:") or String.contains?(window, "# system operation")
    end)
    |> Enum.map(fn {_line, num} ->
      %Finding{
        rule: id(),
        severity: severity(),
        file: file,
        line: num,
        message: "Ash mutation call without actor: in web-layer code",
        suggestion: "Add actor: socket.assigns[:actor] or actor: conn.assigns[:actor]"
      }
    end)
  end

  defp context_window(lines, line_num, radius) do
    start = max(0, line_num - 1 - radius)
    count = radius * 2 + 1

    lines
    |> Enum.slice(start, count)
    |> Enum.join("\n")
  end
end
