# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rule do
  @moduledoc """
  Behaviour for harness rules. Each rule receives a file path and its contents,
  and returns a list of findings.

  Also provides shared helpers used by multiple rules.
  """

  alias Backfill.Harness.Finding

  @callback id() :: String.t()
  @callback description() :: String.t()
  @callback severity() :: :error | :warning
  @callback check(file_path :: String.t(), contents :: String.t()) :: [Finding.t()]

  @doc """
  Returns `[{trimmed_line, line_number}]` after stripping comment lines and
  `@moduledoc`/`@doc` heredoc blocks. Use this in rules that need to match
  only actual code, not documentation or comments.
  """
  @spec code_lines(String.t()) :: [{String.t(), pos_integer()}]
  def code_lines(contents) do
    contents
    |> String.split("\n")
    |> Enum.with_index(1)
    |> reject_non_code()
  end

  @doc """
  Splits code lines into chunks, one per `def`/`defp` function.

  Each chunk is a list of `{line, line_number}` tuples belonging to a single
  function definition. Lines before the first `def`/`defp` form their own chunk.
  """
  @spec chunk_by_function([{String.t(), pos_integer()}]) :: [[{String.t(), pos_integer()}]]
  def chunk_by_function(code_lines) do
    code_lines
    |> Enum.chunk_while(
      [],
      fn {line, num}, acc ->
        if Regex.match?(~r/^\s*defp?\s/, line) and acc != [] do
          {:cont, Enum.reverse(acc), [{line, num}]}
        else
          {:cont, [{line, num} | acc]}
        end
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
    |> Enum.reject(&(&1 == []))
  end

  defp reject_non_code(indexed_lines) do
    {result, _in_doc} =
      Enum.reduce(indexed_lines, {[], false}, fn {line, num}, {acc, in_doc} ->
        trimmed = String.trim_leading(line)

        cond do
          # Comment line — always skip
          String.starts_with?(trimmed, "#") ->
            {acc, in_doc}

          # Inside doc heredoc — look for closing """
          in_doc ->
            closing = String.trim(trimmed) == ~s(""")
            {acc, not closing}

          # Opening a @moduledoc/@doc heredoc — enter doc mode
          Regex.match?(~r/^@(moduledoc|doc)\s+\"\"\"/, trimmed) ->
            {acc, true}

          # Regular code line
          true ->
            {[{trimmed, num} | acc], false}
        end
      end)

    Enum.reverse(result)
  end
end
