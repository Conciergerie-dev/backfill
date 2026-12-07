# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Output do
  @moduledoc """
  Formats harness findings for human or JSON output.
  """

  alias Backfill.Harness.Finding

  @doc """
  Format findings as human-readable text.
  """
  @spec format_human([Finding.t()], float()) :: String.t()
  def format_human(findings, elapsed_seconds) do
    body =
      findings
      |> Enum.map_join("\n", &format_finding/1)

    summary = summary_line(findings, elapsed_seconds)

    if findings == [] do
      summary
    else
      body <> "\n\n" <> summary
    end
  end

  @doc """
  Format findings as JSONL (one JSON object per line).
  """
  @spec format_json([Finding.t()]) :: String.t()
  def format_json(findings) do
    findings
    |> Enum.map_join("\n", fn f ->
      Jason.encode!(%{
        rule: f.rule,
        severity: f.severity,
        file: f.file,
        line: f.line,
        message: f.message,
        suggestion: f.suggestion
      })
    end)
  end

  @doc """
  Returns true if any findings meet or exceed the fail-on threshold.
  """
  @spec should_fail?([Finding.t()], :error | :warning) :: boolean()
  def should_fail?(findings, fail_on) do
    case fail_on do
      :warning -> findings != []
      :error -> Enum.any?(findings, &(&1.severity == :error))
    end
  end

  defp format_finding(%Finding{} = f) do
    severity_tag = if f.severity == :error, do: "[error]", else: "[warning]"
    line = "#{severity_tag} #{f.rule} #{f.file}:#{f.line}\n  #{f.message}"

    if f.suggestion do
      line <> "\n  → #{f.suggestion}"
    else
      line
    end
  end

  defp summary_line(findings, elapsed) do
    errors = Enum.count(findings, &(&1.severity == :error))
    warnings = Enum.count(findings, &(&1.severity == :warning))
    "Found #{errors} error(s), #{warnings} warning(s) in #{Float.round(elapsed, 1)}s"
  end
end
