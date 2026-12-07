# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ApiControllerHelperDrift do
  @moduledoc """
  BF010: Flags API controllers that accumulate projection cleanup helpers or
  mix request normalization, query shaping, and response shaping in one file.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.CodeMetrics
  alias Backfill.Harness.Finding
  alias Backfill.Harness.Rule

  @impl true
  def id, do: "BF010"

  @impl true
  def description, do: "API controller helper drift"

  @impl true
  def severity, do: :warning

  @response_cleanup_prefixes ~w(compact_ serialize_)

  @impl true
  def check(file, contents) do
    if api_controller_file?(file) do
      helpers = helper_definitions(contents)

      []
      |> maybe_add_projection_cleanup_finding(file, contents, helpers)
      |> maybe_add_mixed_concerns_finding(file, helpers)
    else
      []
    end
  end

  defp api_controller_file?(file) do
    String.contains?(file, "/controllers/api/") and
      (Regex.match?(~r/_controller(?:_[a-z0-9]+)?\.ex$/, file) or
         Regex.match?(~r{/(controller|query|params|projection|payloads)\.ex$}, file))
  end

  defp helper_definitions(contents) do
    contents
    |> Rule.code_lines()
    |> Enum.flat_map(fn {line, line_number} ->
      case Regex.run(~r/^defp?\s+([a-zA-Z0-9_!?]+)/, line) do
        [_, name] -> [%{name: name, line: line_number}]
        _ -> []
      end
    end)
  end

  defp maybe_add_projection_cleanup_finding(findings, file, contents, helpers) do
    response_cleanup_helpers =
      Enum.filter(helpers, fn helper ->
        Enum.any?(@response_cleanup_prefixes, &String.starts_with?(helper.name, &1))
      end)

    if uses_shared_projection_helpers?(contents) and response_cleanup_helpers != [] do
      [
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: response_cleanup_helpers |> Enum.map(& &1.line) |> Enum.min(),
          message:
            "API controller defines local projection/serialization cleanup helpers despite shared projected response helpers.",
          suggestion:
            "Move nil-pruning or serialization cleanup into shared controller helpers instead of keeping compact_/serialize_ helpers in the controller."
        }
        | findings
      ]
    else
      findings
    end
  end

  defp maybe_add_mixed_concerns_finding(findings, file, helpers) do
    request_helpers = Enum.filter(helpers, &CodeMetrics.request_helper?(&1.name))
    query_helpers = Enum.filter(helpers, &CodeMetrics.query_helper?(&1.name))
    response_helpers = Enum.filter(helpers, &CodeMetrics.response_helper?(&1.name))

    if request_helpers != [] and query_helpers != [] and response_helpers != [] do
      helper_names =
        [request_helpers, query_helpers, response_helpers]
        |> List.flatten()
        |> Enum.map(& &1.name)
        |> Enum.uniq()
        |> Enum.join(", ")

      [
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line:
            [request_helpers, query_helpers, response_helpers]
            |> List.flatten()
            |> Enum.map(& &1.line)
            |> Enum.min(),
          message:
            "API controller mixes request normalization, query shaping, and response shaping helpers in one file (#{helper_names}).",
          suggestion:
            "Split request normalization, query assembly, and projection shaping into dedicated modules or shared controller helpers."
        }
        | findings
      ]
    else
      findings
    end
  end

  defp uses_shared_projection_helpers?(contents) do
    String.contains?(contents, "serialize_projected_record(") or
      String.contains?(contents, "serialize_projected_list(")
  end
end
