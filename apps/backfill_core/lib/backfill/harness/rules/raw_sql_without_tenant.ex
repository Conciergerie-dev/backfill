# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.RawSqlWithoutTenant do
  @moduledoc """
  BF006: Flags raw SQL queries in files without tenant context.

  File-level check: if a file contains raw SQL (Repo.query, Repo.all, etc.)
  but has no tenant context anywhere in the file, it's flagged.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.Finding

  @impl true
  def id, do: "BF006"

  @impl true
  def description, do: "Raw SQL without tenant context"

  @impl true
  def severity, do: :warning

  @sql_patterns [
    ~r/Repo\.query/,
    ~r/Repo\.all\(/,
    ~r/Repo\.one\(/,
    ~r/Ecto\.Adapters\.SQL\.query/
  ]

  @excluded_paths ["/migrations/", "/seeds/", "/test/", "/harness/", "/repo.ex", "/repo/"]

  @tenant_context_patterns [
    "with_rls",
    "Repo.with_tenant",
    "Repo.put_tenant",
    "put_tenant_session",
    "Repo.checkout",
    "tenant_id",
    "tenant:"
  ]

  @health_patterns ["SELECT 1", "select 1"]

  @impl true
  def check(file, contents) do
    if excluded?(file) do
      []
    else
      sql_lines = find_sql_lines(contents)

      if sql_lines == [] do
        []
      else
        if has_tenant_context?(contents) or health_check_only?(contents) do
          []
        else
          Enum.map(sql_lines, fn {_line, num} ->
            %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: num,
              message: "Raw SQL query without tenant context in file",
              suggestion: "Wrap in Repo.with_tenant/2 or ensure RLS context is set"
            }
          end)
        end
      end
    end
  end

  defp excluded?(file) do
    Enum.any?(@excluded_paths, &String.contains?(file, &1))
  end

  defp find_sql_lines(contents) do
    lines = String.split(contents, "\n")

    lines
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _num} ->
      trimmed = String.trim_leading(line)

      not String.starts_with?(trimmed, "#") and
        Enum.any?(@sql_patterns, &Regex.match?(&1, line))
    end)
  end

  defp has_tenant_context?(contents) do
    Enum.any?(@tenant_context_patterns, &String.contains?(contents, &1))
  end

  defp health_check_only?(contents) do
    Enum.any?(@health_patterns, &String.contains?(contents, &1))
  end
end
