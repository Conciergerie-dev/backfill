# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ResourceMissingRls do
  @moduledoc """
  BF008: Ensures all Postgres-backed Ash resources have the required
  security macros: Ash.Policy.Authorizer, ResourcePolicy, and ResourceRls.

  Three sub-checks, all gated on files that contain both `use Ash.Resource`
  and `AshPostgres.DataLayer` on code lines (comments and doc heredocs are
  stripped before matching).
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @explicit_policy_allowlist [
    "Backfill.Resources.Attachment"
  ]

  @impl true
  def id, do: "BF008"

  @impl true
  def description, do: "Postgres resource missing security macros"

  @impl true
  def severity, do: :error

  @impl true
  def check(file, contents) do
    lines = Rule.code_lines(contents)

    # Gate: only check Postgres-backed Ash resources
    if not (has_code_match?(lines, ~r/use Ash\.Resource/) and
              has_code_match?(lines, ~r/AshPostgres\.DataLayer/)) do
      []
    else
      use_line = find_use_line(lines)
      findings = []

      findings =
        if not has_code_match?(lines, ~r/Ash\.Policy\.Authorizer/) do
          [
            %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: use_line,
              message: "Postgres resource missing Ash.Policy.Authorizer in authorizers list"
            }
            | findings
          ]
        else
          findings
        end

      module_name = find_module_name(lines)
      allowed_explicit_policy? = module_name in @explicit_policy_allowlist

      # Accept either the ResourcePolicy macro or an explicit-policy exception.
      # Keep the exception list narrow so BF008 still catches custom policy blocks
      # that accidentally omit the standard permission guardrails.
      findings =
        if not (has_code_match?(lines, ~r/use\s+.*ResourcePolicy/) or allowed_explicit_policy?) do
          [
            %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: use_line,
              message: "Postgres resource missing use Backfill.ResourcePolicy"
            }
            | findings
          ]
        else
          findings
        end

      findings =
        if not has_code_match?(lines, ~r/use\s+.*ResourceRls/) do
          [
            %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: use_line,
              message: "Postgres resource missing use Backfill.ResourceRls"
            }
            | findings
          ]
        else
          findings
        end

      findings
    end
  end

  defp has_code_match?(lines, regex) do
    Enum.any?(lines, fn {trimmed, _num} -> Regex.match?(regex, trimmed) end)
  end

  defp find_use_line(lines) do
    Enum.find_value(lines, 1, fn {trimmed, num} ->
      if Regex.match?(~r/use Ash\.Resource/, trimmed), do: num
    end)
  end

  defp find_module_name(lines) do
    Enum.find_value(lines, fn {trimmed, _num} ->
      case Regex.run(~r/^defmodule\s+([A-Za-z0-9_.]+)/, trimmed, capture: :all_but_first) do
        [module_name] -> module_name
        _ -> nil
      end
    end)
  end
end
