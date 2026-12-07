# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ObanArgsAtomKeys do
  @moduledoc """
  BF012: Flags atom-key pattern matching on Oban job args in `perform/1`.

  Oban serializes args to JSON, so at runtime keys are always strings.
  Atom-key patterns (`args: %{tenant_id: tid}`) and dot access (`args.tenant_id`)
  silently fail to match at runtime.

  Only checks files containing `use Oban.Worker` and only within `perform` functions.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @impl true
  def id, do: "BF012"

  @impl true
  def description, do: "Atom-key pattern matching on Oban job args (JSON keys are strings)"

  @impl true
  def severity, do: :error

  @atom_key_after_args ~r/args:\s*%\{\s*[a-z_]\w+:/
  @dot_access_args ~r/\bargs\.\w+/

  @impl true
  def check(file, contents) do
    if oban_worker?(contents) do
      contents
      |> Rule.code_lines()
      |> Rule.chunk_by_function()
      |> Enum.filter(&perform_chunk?/1)
      |> Enum.flat_map(&check_perform_chunk(file, &1))
    else
      []
    end
  end

  defp oban_worker?(contents) do
    String.contains?(contents, "use Oban.Worker")
  end

  defp perform_chunk?(chunk) do
    Enum.any?(chunk, fn {line, _} ->
      Regex.match?(~r/^\s*def\s+perform\b/, line)
    end)
  end

  defp check_perform_chunk(file, chunk) do
    atom_key_findings = check_atom_keys(file, chunk)
    dot_access_findings = check_dot_access(file, chunk)
    atom_key_findings ++ dot_access_findings
  end

  # Join chunk lines to handle multi-line patterns, then check for atom keys
  defp check_atom_keys(file, chunk) do
    joined = chunk |> Enum.map(fn {line, _} -> line end) |> Enum.join(" ")

    if Regex.match?(@atom_key_after_args, joined) do
      # Report on the line containing `args:`
      chunk
      |> Enum.filter(fn {line, _} -> String.contains?(line, "args:") end)
      |> Enum.take(1)
      |> Enum.map(fn {_line, num} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Atom-key pattern matching on Oban args (keys are strings at runtime)",
          suggestion: ~s(Use string keys: args: %{"tenant_id" => tid})
        }
      end)
    else
      []
    end
  end

  defp check_dot_access(file, chunk) do
    chunk
    |> Enum.filter(fn {line, _} -> Regex.match?(@dot_access_args, line) end)
    |> Enum.map(fn {_line, num} ->
      %Finding{
        rule: id(),
        severity: severity(),
        file: file,
        line: num,
        message: "Dot access on Oban args (keys are strings at runtime)",
        suggestion: ~s(Use bracket access: args["tenant_id"])
      }
    end)
  end
end
