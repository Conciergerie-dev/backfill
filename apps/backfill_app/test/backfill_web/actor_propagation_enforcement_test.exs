# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ActorPropagationEnforcementTest do
  @moduledoc """
  Source-scan guard for web-layer Ash mutations.

  The Ash domains authorize only when requested. In LiveViews and controllers,
  mutation calls must therefore carry the acting user with `actor:` so policies
  run and audit records attribute the write to the user instead of System.
  """
  use ExUnit.Case, async: true

  @repo_root Path.expand("../../../..", __DIR__)

  @web_dirs [
    Path.join(@repo_root, "apps/backfill_app/lib/backfill_web/live"),
    Path.join(@repo_root, "apps/backfill_app/lib/backfill_web/controllers")
  ]

  @mutation_call ~r/\b[A-Z][A-Za-z0-9_.]*\.(create|update|destroy|mark_notification)_[A-Za-z0-9_]*\s*\(/
  @import_job_call ~r/\bImports\.create_(manual|historical)_import\s*\(/
  @ash_changeset_call ~r/\bAsh\.Changeset\.for_(create|update|destroy)\s*\(/
  @ash_direct_call ~r/\bAsh\.(create|update|destroy)!?\s*\(/

  @allowed_actorless_calls [
    # Public invoice payment flow is unauthenticated and uses signed token authorization.
    {~r|controllers/invoice_pay_controller\.ex$|, ~r/.*/},
    # connector_live threads the actor through the `opts` keyword list forwarded to
    # Imports.create_historical_import/5 (opts includes `actor: socket.assigns[:actor]`),
    # which the static source scanner cannot see inside a variable.
    {~r|live/connector_live\.ex$|, ~r/Imports\.create_historical_import/}
  ]

  test "web-layer Ash mutations pass actor context" do
    violations =
      @web_dirs
      |> Enum.filter(&File.dir?/1)
      |> Enum.flat_map(fn dir ->
        dir
        |> Path.join("**/*.ex")
        |> Path.wildcard()
      end)
      |> Enum.flat_map(&source_violations/1)

    assert violations == [],
           """
           Found web-layer Ash mutation calls without `actor:`.

           Domains use `authorize(:when_requested)`, so missing actor context skips
           per-action authorization and causes AuditNotifier-backed resources to
           record the write as System. Pass `actor: socket.assigns[:actor]` from
           LiveViews/LiveComponents or `actor: conn.assigns.actor` from controllers.

           #{format_violations(violations)}
           """
  end

  defp source_violations(file) do
    relative =
      file
      |> Path.relative_to(@repo_root)
      |> String.replace("\\", "/")

    lines =
      file
      |> File.read!()
      |> String.split("\n")
      |> Enum.with_index(1)

    lines
    |> Enum.with_index()
    |> Enum.flat_map(fn {{line, line_num}, index} ->
      if suspicious_call_start?(line) do
        chunk = call_chunk(lines, index)
        text = chunk_text(chunk)

        if actor_missing?(line, text) and not allowed_actorless_call?(relative, text) do
          [{relative, line_num, compact(text)}]
        else
          []
        end
      else
        []
      end
    end)
    |> Enum.uniq()
  end

  defp suspicious_call_start?(line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, "#") ->
        false

      Regex.match?(@ash_changeset_call, line) ->
        true

      Regex.match?(@ash_direct_call, line) ->
        not String.starts_with?(trimmed, "|>")

      Regex.match?(@mutation_call, line) ->
        true

      Regex.match?(@import_job_call, line) ->
        true

      true ->
        false
    end
  end

  defp actor_missing?(line, text) do
    cond do
      String.contains?(text, "actor:") ->
        false

      Regex.match?(@ash_changeset_call, line) ->
        true

      Regex.match?(@ash_direct_call, line) ->
        String.contains?(text, "tenant:")

      Regex.match?(@import_job_call, line) ->
        true

      Regex.match?(@mutation_call, line) ->
        String.contains?(text, "tenant:")

      true ->
        false
    end
  end

  defp call_chunk(lines, index) do
    lines
    |> Enum.drop(index)
    |> Enum.reduce_while({[], 0, false}, fn {line, line_num}, {acc, balance, opened?} ->
      opened? = opened? or String.contains?(line, "(")
      balance = balance + paren_delta(line)
      acc = [{line, line_num} | acc]

      if opened? and balance <= 0 do
        {:halt, Enum.reverse(acc)}
      else
        {:cont, {acc, balance, opened?}}
      end
    end)
    |> case do
      chunk when is_list(chunk) -> chunk
      {acc, _balance, _opened?} -> Enum.reverse(acc)
    end
  end

  defp paren_delta(line) do
    open_count =
      line
      |> String.graphemes()
      |> Enum.count(&(&1 == "("))

    close_count =
      line
      |> String.graphemes()
      |> Enum.count(&(&1 == ")"))

    open_count - close_count
  end

  defp allowed_actorless_call?(relative, text) do
    Enum.any?(@allowed_actorless_calls, fn {file_pattern, call_pattern} ->
      Regex.match?(file_pattern, relative) and Regex.match?(call_pattern, text)
    end)
  end

  defp chunk_text(lines) when is_list(lines) do
    Enum.map_join(lines, "\n", fn {line, _line_num} -> line end)
  end

  defp compact(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp format_violations(violations) do
    Enum.map_join(violations, "\n", fn {file, line_num, line} ->
      "  #{file}:#{line_num} - #{line}"
    end)
  end
end
