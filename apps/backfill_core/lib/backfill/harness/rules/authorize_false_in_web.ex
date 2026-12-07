# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.AuthorizeFalseInWeb do
  @moduledoc """
  BF001: Flags `authorize?: false` on mutations in web-layer code.

  Reads with `authorize?: false` are common and legitimate (loading data
  for dropdowns, display). Only mutations are flagged because skipping
  authorization on a create/update/destroy is always a bug in the web layer.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.Finding

  @impl true
  def id, do: "BF001"

  @impl true
  def description, do: "authorize?: false on mutation in web layer"

  @impl true
  def severity, do: :error

  @mutation_indicators ~w(
    Ash.create Ash.create! Ash.update Ash.update! Ash.destroy Ash.destroy!
    Ash.bulk_create Ash.bulk_create! Ash.bulk_update Ash.bulk_update!
    Ash.bulk_destroy Ash.bulk_destroy!
    Ash.Changeset.for_create Ash.Changeset.for_update Ash.Changeset.for_destroy
    for_create for_update for_destroy
  )

  @mutation_fn_patterns ~w(create_ update_ destroy_ delete_ soft_delete_ upsert_)

  @read_only_indicators ~w(for_read Ash.read Ash.read! Ash.read_one Ash.read_one! Ash.get Ash.get! list_ get_)

  @impl true
  def check(file, contents) do
    lines = String.split(contents, "\n")

    lines
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _num} ->
      trimmed = String.trim_leading(line)

      not String.starts_with?(trimmed, "#") and
        Regex.match?(~r/authorize\?.*false/, line)
    end)
    |> Enum.reject(fn {line, _num} ->
      read_call_on_line?(line)
    end)
    |> Enum.filter(fn {_line, num} ->
      mutation_context?(lines, num)
    end)
    |> Enum.map(fn {_line, num} ->
      %Finding{
        rule: id(),
        severity: severity(),
        file: file,
        line: num,
        message: "authorize?: false on mutation in web-layer code",
        suggestion: "Remove authorize?: false or pass actor: to authorize the mutation"
      }
    end)
  end

  defp mutation_context?(lines, line_num) do
    window = context_window(lines, line_num, 3)

    has_mutation =
      Enum.any?(@mutation_indicators, fn indicator ->
        String.contains?(window, indicator)
      end) or
        Enum.any?(@mutation_fn_patterns, fn pattern ->
          String.contains?(window, pattern)
        end)

    only_reads =
      not has_mutation and
        Enum.any?(@read_only_indicators, fn indicator ->
          String.contains?(window, indicator)
        end)

    has_mutation and not only_reads
  end

  # If the authorize?: false line itself is a read call, skip it —
  # the nearby mutation context is a red herring (e.g. delete_lines nearby)
  defp read_call_on_line?(line) do
    Enum.any?(@read_only_indicators, &String.contains?(line, &1))
  end

  defp context_window(lines, line_num, radius) do
    start = max(0, line_num - 1 - radius)
    count = radius * 2 + 1

    lines
    |> Enum.slice(start, count)
    |> Enum.join("\n")
  end
end
