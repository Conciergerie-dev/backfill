# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Currency.Safety do
  @shortdoc "Rejects newly introduced fixed-scale currency assumptions"
  @moduledoc """
  Checks added production lines for fixed two-decimal money conversion, hard-coded
  USD formatting, and leaf-level currency selectors.

      mix backfill.currency.safety HEAD^1

  Existing debt is intentionally outside this diff gate. Compatibility code must be
  isolated in `Backfill.Money.Currency` or an explicitly reviewed provider adapter.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  @patterns [
    {~r/(?:\*|\/)\s*100\b/, "fixed * 100 or / 100 money conversion"},
    {~r/Decimal\.mult\(\s*(?:[^,\n]+,\s*)?(?:Decimal\.new\(\s*)?100\b/,
     "fixed Decimal.mult by 100 money conversion"},
    {~r/Decimal\.round\(\s*(?:[^,\n]+,\s*)?2(?:\s*,|\s*\))/, "fixed two-decimal Decimal.round"},
    {~r/\.toFixed\(\s*2\s*\)/, "fixed two-decimal JavaScript toFixed"},
    {~r/format_currency\([^\n]+,\s*"USD"/, "hard-coded USD formatter"},
    {~r/options=\{\[\{\s*"USD"\s*,\s*"USD"\}/, "hard-coded currency selector"}
  ]

  @impl Mix.Task
  def run(args) do
    base = List.first(args) || "HEAD^1"

    {diff, status} =
      System.cmd("git", ["diff", "--unified=0", "--no-ext-diff", base, "--", "apps", "packages"],
        stderr_to_stdout: true
      )

    if status != 0, do: Mix.raise("unable to inspect currency-safety diff:\n#{diff}")

    violations = added_production_violations(diff)

    if violations != [] do
      details =
        Enum.map_join(violations, "\n", fn {file, line, reason} ->
          "  #{file}: #{reason}\n    #{line}"
        end)

      Mix.raise("new unsafe currency assumptions detected:\n#{details}")
    end

    Mix.shell().info("Currency safety diff check passed")
  end

  @doc false
  def added_production_violations(diff) do
    diff
    |> String.split("\n")
    |> Enum.reduce({nil, []}, fn line, {file, violations} ->
      cond do
        String.starts_with?(line, "+++ b/") ->
          {String.replace_prefix(line, "+++ b/", ""), violations}

        production_file?(file) and String.starts_with?(line, "+") and
            not String.starts_with?(line, "+++") ->
          source = String.trim_leading(line, "+")
          {file, violations ++ violations_for_line(file, source)}

        true ->
          {file, violations}
      end
    end)
    |> elem(1)
  end

  defp violations_for_line(file, source) do
    for {pattern, reason} <- @patterns,
        Regex.match?(pattern, source),
        do: {file, source, reason}
  end

  defp production_file?(nil), do: false

  defp production_file?(file) do
    Path.extname(file) in [".ex", ".heex", ".js", ".jsx", ".ts", ".tsx"] and
      not String.contains?(file, "/test/") and
      not String.contains?(file, "/fixtures/") and
      file != "apps/backfill_core/lib/mix/tasks/backfill.currency.safety.ex" and
      file != "apps/backfill_core/lib/backfill/money/currency.ex"
  end
end
