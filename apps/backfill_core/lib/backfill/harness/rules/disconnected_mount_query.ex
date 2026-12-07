# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.DisconnectedMountQuery do
  @moduledoc """
  BF014: Flags domain/DB calls in `mount/3` that aren't inside a positive
  `connected?(socket)` block.

  LiveView mount runs twice: once for the static render (disconnected) and
  once for the WebSocket connect. DB queries in the disconnected mount waste
  resources and can cause RLS issues.

  Uses indentation-based block tracking and one level of local-helper tracing.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @impl true
  def id, do: "BF014"

  @impl true
  def description, do: "Domain/DB call in mount without connected?(socket) guard"

  @impl true
  def severity, do: :error

  @db_patterns [
    ~r/Ash\.read/,
    ~r/Ash\.get/,
    ~r/Ash\.create/,
    ~r/Ash\.update/,
    ~r/Ash\.destroy/,
    ~r/Ash\.stream/,
    ~r/Repo\.all/,
    ~r/Repo\.one/,
    ~r/Repo\.get/,
    ~r/Repo\.query/,
    ~r/Repo\.aggregate/
  ]

  @domain_patterns [
    ~r/\bFinance\./,
    ~r/\bBanking\./,
    ~r/\bImport\.\w/,
    ~r/\bLedger\./,
    ~r/\bPlatform\./,
    ~r/\bInbox\./,
    ~r/\bProcurement\./,
    ~r/\bNotifications\./,
    ~r/\bDocument\./,
    ~r/\bStripe\./,
    ~r/\bWorkflow\./,
    ~r/\bTenants\./,
    ~r/\bAdmin\./,
    ~r/\bDashboardData\./,
    ~r/\bSetupChecklist\./,
    ~r/\bData\.load_/,
    ~r/\bData\.get_/,
    ~r/\bData\.fetch_/
  ]

  # Regex to extract local function calls (not preceded by a dot)
  @local_call_pattern ~r/(?:^|[^.\w])(\w+)\(/

  @impl true
  def check(file, contents) do
    if live_view_file?(file) do
      all_chunks =
        contents
        |> raw_code_lines()
        |> Rule.chunk_by_function()

      mount_chunks = Enum.filter(all_chunks, &mount_chunk?/1)

      Enum.flat_map(mount_chunks, &check_mount_chunk(file, &1, all_chunks))
    else
      []
    end
  end

  defp live_view_file?(path) do
    String.contains?(path, "/live/") and String.ends_with?(path, ".ex")
  end

  defp mount_chunk?(chunk) do
    Enum.any?(chunk, fn {line, _} ->
      trimmed = String.trim_leading(line)
      Regex.match?(~r/^\s*def\s+mount\b/, trimmed)
    end)
  end

  defp check_mount_chunk(file, chunk, all_chunks) do
    # Exclude mount chunk itself from helper lookup to avoid self-reference
    helper_chunks = all_chunks -- [chunk]

    {findings, _guarded, _indent} =
      Enum.reduce(chunk, {[], false, nil}, fn {raw_line, line_num},
                                              {acc, guarded, connected_indent} ->
        indent = indent_level(raw_line)
        trimmed = String.trim_leading(raw_line)

        cond do
          # Skip def/defp lines — they're definitions, not call sites
          Regex.match?(~r/^\s*defp?\s/, trimmed) ->
            {acc, guarded, connected_indent}

          positive_connected_guard?(trimmed) ->
            {acc, true, indent}

          guarded and indent <= connected_indent and
              (String.starts_with?(trimmed, "end") or String.starts_with?(trimmed, "else")) ->
            {acc, false, nil}

          not guarded and (has_db_pattern?(trimmed) or has_domain_pattern?(trimmed)) ->
            finding = %Finding{
              rule: id(),
              severity: severity(),
              file: file,
              line: line_num,
              message: "Domain/DB call in mount without connected?(socket) guard",
              suggestion:
                "Move DB calls inside `if connected?(socket) do ... end` or defer to handle_params"
            }

            {[finding | acc], guarded, connected_indent}

          not guarded ->
            # Check local helper calls
            helper_findings = check_local_helpers(file, trimmed, line_num, helper_chunks)
            {helper_findings ++ acc, guarded, connected_indent}

          true ->
            {acc, guarded, connected_indent}
        end
      end)

    Enum.reverse(findings)
  end

  defp check_local_helpers(file, trimmed, line_num, all_chunks) do
    @local_call_pattern
    |> Regex.scan(trimmed)
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.filter(&helper_has_db_call?(all_chunks, &1))
    |> Enum.take(1)
    |> Enum.map(fn _name ->
      %Finding{
        rule: id(),
        severity: severity(),
        file: file,
        line: line_num,
        message: "Domain/DB call in mount without connected?(socket) guard",
        suggestion:
          "Move DB calls inside `if connected?(socket) do ... end` or defer to handle_params"
      }
    end)
  end

  defp helper_has_db_call?(all_chunks, helper_name) do
    all_chunks
    |> Enum.filter(fn chunk ->
      Enum.any?(chunk, fn {line, _} ->
        trimmed = String.trim_leading(line)
        Regex.match?(~r/^\s*defp?\s+#{Regex.escape(helper_name)}\b/, trimmed)
      end)
    end)
    |> Enum.any?(fn chunk ->
      Enum.any?(chunk, fn {line, _} ->
        trimmed = String.trim_leading(line)
        has_db_pattern?(trimmed) or has_domain_pattern?(trimmed)
      end)
    end)
  end

  defp positive_connected_guard?(trimmed) do
    Regex.match?(~r/connected\?\(\w+\)/, trimmed) and
      not Regex.match?(~r/(unless\s|if\s+(not\s+|!)).*connected\?\(\w+\)/, trimmed)
  end

  defp has_db_pattern?(line) do
    Enum.any?(@db_patterns, &Regex.match?(&1, line))
  end

  defp has_domain_pattern?(line) do
    Enum.any?(@domain_patterns, &Regex.match?(&1, line))
  end

  defp indent_level(line) do
    byte_size(line) - byte_size(String.trim_leading(line))
  end

  # Returns {raw_line, line_number} tuples with comments/docs filtered out
  # but indentation preserved.
  defp raw_code_lines(contents) do
    {result, _in_doc} =
      contents
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce({[], false}, fn {line, num}, {acc, in_doc} ->
        trimmed = String.trim_leading(line)

        cond do
          String.starts_with?(trimmed, "#") ->
            {acc, in_doc}

          in_doc ->
            closing = String.trim(trimmed) == ~s(""")
            {acc, not closing}

          Regex.match?(~r/^@(moduledoc|doc)\s+\"\"\"/, trimmed) ->
            {acc, true}

          true ->
            {[{line, num} | acc], false}
        end
      end)

    Enum.reverse(result)
  end
end
