# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.WebLayerHelperDrift do
  @moduledoc """
  BF011: Flags broader web-layer helper drift across LiveViews and
  web helpers when files mix request normalization, query shaping, and response
  shaping helpers or accumulate too many helper families.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.CodeMetrics
  alias Backfill.Harness.Finding
  alias Backfill.Harness.Rule

  @impl true
  def id, do: "BF011"

  @impl true
  def description, do: "Web-layer helper drift"

  @impl true
  def severity, do: :warning

  @helper_prefixes ~w(maybe_ normalize_ project_ compact_ serialize_ build_ load_ parse_)

  @impl true
  def check(file, contents) do
    if web_layer_file?(file) and not support_split_file?(file) do
      helpers = helper_definitions(contents)

      []
      |> maybe_add_helper_family_finding(file, helpers)
      |> maybe_add_mixed_concerns_finding(file, helpers)
    else
      []
    end
  end

  defp web_layer_file?(path) do
    String.contains?(path, "/backfill_web/") and
      (String.contains?(path, "/live/") or
         String.contains?(path, "/mcp/") or
         String.contains?(path, "/helpers/"))
  end

  defp support_split_file?(path) do
    Enum.any?(~w(/data.ex /views.ex /components.ex /form.ex), &String.ends_with?(path, &1))
  end

  defp helper_definitions(contents) do
    contents
    |> Rule.code_lines()
    |> Enum.flat_map(fn {line, line_number} ->
      case Regex.run(~r/^defp\s+([a-zA-Z0-9_!?]+)/, line) do
        [_, name] -> [%{name: name, line: line_number}]
        _ -> []
      end
    end)
  end

  defp maybe_add_helper_family_finding(findings, file, helpers) do
    if mixed_concerns?(helpers) do
      findings
    else
      do_maybe_add_helper_family_finding(findings, file, helpers)
    end
  end

  defp do_maybe_add_helper_family_finding(findings, file, helpers) do
    prefixed_helpers =
      Enum.filter(helpers, fn helper ->
        Enum.any?(@helper_prefixes, &String.starts_with?(helper.name, &1))
      end)

    helper_groups =
      prefixed_helpers
      |> Enum.map(&helper_prefix/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if helper_family_sprawl?(prefixed_helpers, helper_groups) do
      [
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: prefixed_helpers |> Enum.map(& &1.line) |> Enum.min(),
          message:
            "Web-layer file defines #{length(prefixed_helpers)} helper-prefixed private clauses across #{length(helper_groups)} helper families (#{Enum.join(helper_groups, ", ")}).",
          suggestion:
            "Split shared parsing, query loading, or serialization helpers into dedicated modules before the adapter layer keeps growing."
        }
        | findings
      ]
    else
      findings
    end
  end

  defp maybe_add_mixed_concerns_finding(findings, file, helpers) do
    if mixed_concerns?(helpers) do
      request_helpers = Enum.filter(helpers, &CodeMetrics.request_helper?(&1.name))
      query_helpers = Enum.filter(helpers, &CodeMetrics.query_helper?(&1.name))
      response_helpers = Enum.filter(helpers, &CodeMetrics.response_helper?(&1.name))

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
            "Web-layer file mixes request normalization, query shaping, and response shaping helpers in one module (#{helper_names}).",
          suggestion:
            "Keep LiveViews and helpers focused on orchestration; move parsing, query assembly, or projection shaping into shared modules."
        }
        | findings
      ]
    else
      findings
    end
  end

  defp mixed_concerns?(helpers) do
    CodeMetrics.mixed_concerns?(helpers, & &1.name)
  end

  defp helper_family_sprawl?(prefixed_helpers, helper_groups) do
    length(prefixed_helpers) >= 7 and length(helper_groups) >= 4
  end

  defp helper_prefix(%{name: name}) do
    Enum.find(@helper_prefixes, &String.starts_with?(name, &1))
  end
end
