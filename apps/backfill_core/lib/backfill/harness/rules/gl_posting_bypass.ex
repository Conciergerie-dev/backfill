# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.GlPostingBypass do
  @moduledoc """
  BF003: Flags direct mutation of GL-posting resources from web/core service code.

  GL-posting resources (Invoice, Expense, Payment, etc.) must flow through
  their reactor/workflow pipeline to guarantee canonical versioning and
  journal entry generation. Direct Ash changesets or domain create/update
  calls bypass this pipeline.

  Ported from `reactor_compliance_test.exs`.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.Finding
  alias Backfill.Provenance.GlMutationRegistry

  @impl true
  def id, do: "BF003"

  @impl true
  def description, do: "Direct mutation of GL-posting resource outside workflow boundary"

  @impl true
  def severity, do: :error

  @gl_resource_aliases GlMutationRegistry.resource_aliases()
  @gl_resource_names GlMutationRegistry.resource_names()
  @gl_resource_name_pattern GlMutationRegistry.resource_name_pattern()
  @direct_create_pattern GlMutationRegistry.direct_domain_create_patterns()
                         |> Enum.map_join("|", &Regex.source/1)
                         |> Regex.compile!()
  @direct_update_pattern GlMutationRegistry.direct_domain_update_patterns()
                         |> Enum.map_join("|", &Regex.source/1)
                         |> Regex.compile!()
  @gl_surface_markers GlMutationRegistry.surface_markers()
  @allowed_direct_mutation_path_patterns GlMutationRegistry.pipeline_internal_path_patterns()

  @impl true
  def check(file, contents) do
    if allowed_direct_mutation_file?(file) do
      []
    else
      check_file(file, contents)
    end
  end

  defp check_file(file, contents) do
    lines = String.split(contents, "\n")
    annotated_lines = lines |> Enum.with_index(1) |> annotate_pipeline_context()
    gl_surface? = gl_surface_file?(file)

    changeset_create_findings =
      annotated_lines
      |> Enum.filter(fn {line, _num, resource_context} ->
        direct_changeset_create_call?(line, resource_context)
      end)
      |> Enum.map(fn {_line, num, _resource_context} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Direct Ash.Changeset.for_create / Ash.create on GL-posting resource",
          suggestion: "Use the corresponding workflow's process/2 function instead"
        }
      end)

    changeset_update_findings =
      annotated_lines
      |> Enum.filter(fn {line, _num, _resource_context} ->
        direct_changeset_update_call?(gl_surface?, line)
      end)
      |> Enum.map(fn {_line, num, _resource_context} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Direct Ash update/destroy on GL-posting resource",
          suggestion: "Use the corresponding workflow update/delete function instead"
        }
      end)

    domain_create_findings =
      annotated_lines
      |> Enum.filter(fn {line, _num, _resource_context} ->
        direct_domain_create_call?(file, line)
      end)
      |> Enum.map(fn {_line, num, _resource_context} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Direct domain create call on GL-posting resource",
          suggestion: "Use the corresponding workflow's process/2 function instead"
        }
      end)

    domain_update_findings =
      annotated_lines
      |> Enum.filter(fn {line, _num, _resource_context} ->
        direct_domain_update_call?(file, line)
      end)
      |> Enum.map(fn {_line, num, _resource_context} ->
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: num,
          message: "Direct domain update call on GL-posting resource",
          suggestion: "Use the corresponding workflow update function instead"
        }
      end)

    changeset_create_findings ++
      changeset_update_findings ++
      domain_create_findings ++ domain_update_findings
  end

  defp direct_changeset_create_call?(line, resource_context) do
    trimmed = String.trim_leading(line)

    not String.starts_with?(trimmed, "#") and
      not String.contains?(trimmed, "do: \"") and
      ((String.contains?(line, "for_create") and
          (not is_nil(resource_context) or gl_resource_reference?(line))) ||
         direct_ash_create_call?(line))
  end

  defp direct_changeset_update_call?(gl_surface?, line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, "#") -> false
      not gl_surface? -> false
      String.contains?(line, "Ash.destroy") -> true
      String.contains?(line, "for_update") and not String.contains?(line, ":void") -> true
      String.contains?(line, "Ash.update") and not String.contains?(line, ":void") -> true
      true -> false
    end
  end

  defp direct_domain_create_call?(file, line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, "#") -> false
      String.starts_with?(trimmed, "def ") -> false
      String.starts_with?(trimmed, "defp ") -> false
      String.contains?(trimmed, "do: \"") -> false
      not Regex.match?(@direct_create_pattern, line) -> false
      GlMutationRegistry.allowed_direct_call?(file, line) -> false
      true -> true
    end
  end

  defp direct_domain_update_call?(file, line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, "#") -> false
      String.starts_with?(trimmed, "def ") -> false
      String.starts_with?(trimmed, "defp ") -> false
      String.contains?(trimmed, "do: \"") -> false
      not Regex.match?(@direct_update_pattern, line) -> false
      GlMutationRegistry.allowed_direct_call?(file, line) -> false
      true -> true
    end
  end

  defp gl_surface_file?(file) do
    normalized = String.replace(file, "\\", "/")
    Enum.any?(@gl_surface_markers, &String.contains?(normalized, &1))
  end

  defp annotate_pipeline_context(lines) do
    {annotated, _context} =
      Enum.map_reduce(lines, nil, fn {line, num}, context ->
        context = pipeline_context(line, context)
        {{line, num, context}, context}
      end)

    annotated
  end

  defp pipeline_context(line, context) do
    trimmed = String.trim(line)

    cond do
      trimmed == "" -> nil
      String.starts_with?(trimmed, "#") -> context
      resource = pipeline_resource(line) -> resource
      context && String.starts_with?(trimmed, "|>") -> context
      true -> nil
    end
  end

  defp pipeline_resource(line) do
    trimmed =
      line
      |> String.trim()
      |> String.trim_trailing(",")

    cond do
      trimmed in @gl_resource_names ->
        trimmed

      Enum.any?(@gl_resource_aliases, &String.ends_with?(trimmed, &1)) ->
        trimmed

      true ->
        nil
    end
  end

  defp direct_ash_create_call?(line) do
    String.contains?(line, "Ash.create") and gl_resource_reference?(line)
  end

  defp gl_resource_reference?(line) do
    Regex.match?(@gl_resource_name_pattern, line) or
      Enum.any?(@gl_resource_aliases, &String.contains?(line, &1))
  end

  defp allowed_direct_mutation_file?(file) do
    normalized =
      file
      |> String.replace("\\", "/")
      |> relative_apps_path()

    normalized in (GlMutationRegistry.pipeline_implementation_paths() ++
                     GlMutationRegistry.allowed_direct_writer_paths()) or
      Enum.any?(@allowed_direct_mutation_path_patterns, &Regex.match?(&1, normalized))
  end

  defp relative_apps_path(path) do
    case :binary.match(path, "apps/") do
      {index, _length} -> binary_part(path, index, byte_size(path) - index)
      :nomatch -> path
    end
  end
end
