# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.AccountCodeLookup do
  @moduledoc """
  BF004: Flags queries that filter on account_code instead of account_id.

  Account codes are display values that can change. Lookups should use
  account_id (the stable reference) instead.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.Finding

  @impl true
  def id, do: "BF004"

  @impl true
  def description, do: "Query filtering on account_code instead of account_id"

  @impl true
  def severity, do: :error

  @patterns [
    ~r/filter\(.*account_code\s*==/,
    ~r/where.*account_code\s*=/,
    ~r/get_by.*account_code/
  ]

  @excluded_paths ["/reports/", "/export/", "/csv/"]

  @impl true
  def check(file, contents) do
    if Enum.any?(@excluded_paths, &String.contains?(file, &1)) do
      []
    else
      lines = String.split(contents, "\n")

      lines
      |> Enum.with_index(1)
      |> Enum.filter(fn {line, _num} ->
        trimmed = String.trim_leading(line)

        not String.starts_with?(trimmed, "#") and
          Enum.any?(@patterns, &Regex.match?(&1, line))
      end)
      |> Enum.map(fn {_line, num} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Query filters on account_code — use account_id instead",
          suggestion: "Look up the account by code first, then filter by account_id"
        }
      end)
    end
  end
end
