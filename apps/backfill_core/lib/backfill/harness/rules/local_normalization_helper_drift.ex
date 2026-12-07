# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.LocalNormalizationHelperDrift do
  @moduledoc """
  BF013: Flags local normalization/serialization helpers in adapter and
  canonical-contract modules when they look generic enough to belong in a
  shared utility instead of a leaf module.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.CodeMetrics
  alias Backfill.Harness.Finding
  alias Backfill.Harness.Rule

  @impl true
  def id, do: "BF013"

  @impl true
  def description, do: "Local normalization helper drift"

  @impl true
  def severity, do: :warning

  @impl true
  def check(file, contents) do
    if candidate_file?(file) and not CodeMetrics.normalization_utility_file?(file) do
      helpers = private_helper_definitions(contents)
      normalization_helpers = Enum.filter(helpers, &CodeMetrics.normalization_helper?(&1.name))

      exact_generic_helpers =
        Enum.filter(helpers, &CodeMetrics.exact_generic_normalization_name?(&1.name))

      helper_families =
        normalization_helpers
        |> Enum.map(&CodeMetrics.normalization_helper_family(&1.name))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      if exact_generic_helpers != [] or
           helper_family_sprawl?(normalization_helpers, helper_families) do
        [
          %Finding{
            rule: id(),
            severity: severity(),
            file: file,
            line: normalization_helpers |> Enum.map(& &1.line) |> Enum.min(),
            message:
              "Module defines local normalization helpers (#{helper_names(normalization_helpers)}).",
            suggestion:
              "Move generic normalize_/stringify_/humanize_/serialize_ helpers into a shared utility module unless this file is the explicit normalization home."
          }
        ]
      else
        []
      end
    else
      []
    end
  end

  defp candidate_file?(file) do
    String.ends_with?(file, ".ex") and
      (String.contains?(file, "/backfill_web/") or
         String.contains?(file, "/contracts/canonical/") or
         String.contains?(file, "/export/"))
  end

  defp private_helper_definitions(contents) do
    contents
    |> Rule.code_lines()
    |> Enum.flat_map(fn {line, line_number} ->
      case Regex.run(~r/^defp\s+([a-zA-Z0-9_!?]+)/, line) do
        [_, name] -> [%{name: name, line: line_number}]
        _ -> []
      end
    end)
  end

  defp helper_family_sprawl?(helpers, families) do
    length(helpers) >= 3 and length(families) >= 2
  end

  defp helper_names(helpers) do
    helpers
    |> Enum.map(& &1.name)
    |> Enum.uniq()
    |> Enum.join(", ")
  end
end
