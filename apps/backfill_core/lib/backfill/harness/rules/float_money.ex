# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.FloatMoney do
  @moduledoc """
  BF005: Flags `:float` attribute types in files that deal with money.

  Floating point is never appropriate for monetary values due to
  precision loss. Use `:decimal` or `Money.Ecto.Amount.Type` instead.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @impl true
  def id, do: "BF005"

  @impl true
  def description, do: ":float type used for monetary value"

  @impl true
  def severity, do: :error

  @money_term ~r/amount|balance|total|price|cost|rate|credit|debit/i

  @impl true
  def check(file, contents) do
    # Bail fast if no :float in file
    if not String.contains?(contents, ":float") do
      []
    else
      contents
      |> Rule.code_lines()
      |> Enum.filter(fn {trimmed, _num} ->
        String.contains?(trimmed, ":float") and
          Regex.match?(@money_term, trimmed)
      end)
      |> Enum.map(fn {_trimmed, num} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: ":float type on a monetary field",
          suggestion: "Use :decimal or Money.Ecto.Amount.Type instead of :float"
        }
      end)
    end
  end
end
