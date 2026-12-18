# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.CI.CredoDiff do
  @moduledoc false

  alias Credo.CLI.Command.Diff.{DiffCommand, Task.GetGitDiff}
  alias Credo.Execution
  alias Credo.Issue

  @cache_version 1
  @no_trigger Issue.no_trigger()

  def run(base, cache) do
    {revision, 0} = System.cmd("git", ["rev-parse", "--verify", "#{base}^{commit}"])

    inputs = [
      revision,
      System.version(),
      :erlang.system_info(:system_version),
      File.read!("mix.lock"),
      File.read!(".credo.exs"),
      File.read!(__ENV__.file)
    ]

    fingerprint = :crypto.hash(:sha256, inputs) |> Base.encode16(case: :lower)
    {:ok, _} = Application.ensure_all_started(:credo)

    exec =
      ["diff", "--from-git-ref", base, "--strict"]
      |> Execution.build()
      |> Execution.prepend_task(
        nil,
        DiffCommand,
        :print_previous_analysis,
        {__MODULE__, {base, cache, fingerprint}}
      )
      |> Execution.run()

    previous = Execution.get_assign(exec, "credo.diff.previous_exec")

    if previous && !exec.halted && !Execution.get_assign(exec, "backfill.cache_hit") do
      dirname = Execution.get_assign(exec, "credo.diff.previous_dirname")
      write_cache!(cache, fingerprint, dirname, Execution.get_issues(previous))
      IO.puts("Saved strict Credo baseline for #{String.trim(revision)}")
    end

    status = Execution.get_exit_status(exec)
    if status != 0, do: System.halt(status)
    if exec.halted, do: System.halt(1)
  end

  # Credo's GetGitDiff accepts a previous execution. Supply only its issues.
  # The native diff still scans the entire working tree and determines exit status.
  def call(exec, {base, cache, fingerprint}) do
    with {:ok, binary} <- File.read(cache),
         {:ok,
          %{
            "version" => @cache_version,
            "fingerprint" => ^fingerprint,
            "dirname" => dirname,
            "issues" => raw_issues
          }}
         when is_binary(dirname) and is_list(raw_issues) <- JSON.decode(binary),
         {:ok, issues} <- decode_issues(raw_issues) do
      previous = Execution.build() |> Execution.put_issues(issues)
      IO.puts("Reusing strict Credo baseline for #{base}")

      exec
      |> GetGitDiff.store_resulting_execution(base, dirname, previous, {:git, base})
      |> Execution.put_assign("backfill.cache_hit", true)
    else
      _ -> exec
    end
  end

  defp write_cache!(cache, fingerprint, dirname, issues) do
    payload = %{
      "version" => @cache_version,
      "fingerprint" => fingerprint,
      "dirname" => dirname,
      "issues" => Enum.map(issues, &encode_issue/1)
    }

    File.mkdir_p!(Path.dirname(cache))
    tmp = cache <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(8))
    File.write!(tmp, JSON.encode!(payload))
    File.rename!(tmp, cache)
  end

  defp encode_issue(%Issue{} = issue) do
    %{
      "filename" => issue.filename,
      "line_no" => issue.line_no,
      "column" => issue.column,
      "category" => encode_atom(issue.category),
      "message" => issue.message,
      "trigger" => encode_trigger(issue.trigger),
      "scope" => issue.scope,
      "check" => encode_atom(issue.check),
      "priority" => issue.priority,
      "severity" => issue.severity,
      "exit_status" => issue.exit_status
    }
  end

  defp decode_issues(raw_issues) do
    result =
      Enum.reduce_while(raw_issues, {:ok, []}, fn raw, {:ok, acc} ->
        case decode_issue(raw) do
          {:ok, issue} -> {:cont, {:ok, [issue | acc]}}
          :error -> {:halt, :error}
        end
      end)

    case result do
      {:ok, issues} -> {:ok, Enum.reverse(issues)}
      :error -> :error
    end
  end

  defp decode_issue(%{
         "filename" => filename,
         "line_no" => line_no,
         "column" => column,
         "category" => raw_category,
         "message" => message,
         "trigger" => raw_trigger,
         "scope" => scope,
         "check" => raw_check,
         "priority" => priority,
         "severity" => severity,
         "exit_status" => exit_status
       }) do
    with true <-
           optional_binary?(filename) and optional_binary?(message) and optional_binary?(scope),
         true <-
           optional_integer?(line_no) and optional_integer?(column) and
             optional_integer?(priority),
         true <- optional_number?(severity) and is_integer(exit_status),
         {:ok, category} <- decode_optional_atom(raw_category),
         {:ok, check} <- decode_optional_atom(raw_check),
         {:ok, trigger} <- decode_trigger(raw_trigger) do
      {:ok,
       %Issue{
         filename: filename,
         line_no: line_no,
         column: column,
         category: category,
         message: message,
         trigger: trigger,
         scope: scope,
         check: check,
         priority: priority,
         severity: severity,
         exit_status: exit_status
       }}
    else
      _ -> :error
    end
  end

  defp decode_issue(_), do: :error

  defp encode_atom(nil), do: nil
  defp encode_atom(atom) when is_atom(atom), do: Atom.to_string(atom)

  defp decode_optional_atom(nil), do: {:ok, nil}
  defp decode_optional_atom(value) when is_binary(value), do: decode_existing_atom(value)
  defp decode_optional_atom(_), do: :error

  defp decode_existing_atom(value) do
    {:ok, String.to_existing_atom(value)}
  rescue
    ArgumentError -> :error
  end

  defp encode_trigger(@no_trigger), do: %{"type" => "no_trigger"}
  defp encode_trigger(nil), do: nil
  defp encode_trigger(trigger) when is_binary(trigger), do: trigger

  defp encode_trigger(trigger) when is_atom(trigger),
    do: %{"type" => "atom", "value" => Atom.to_string(trigger)}

  defp encode_trigger(trigger), do: to_string(trigger)

  defp decode_trigger(%{"type" => "no_trigger"}), do: {:ok, @no_trigger}
  defp decode_trigger(nil), do: {:ok, nil}
  defp decode_trigger(trigger) when is_binary(trigger), do: {:ok, trigger}

  defp decode_trigger(%{"type" => "atom", "value" => value}) when is_binary(value),
    do: decode_existing_atom(value)

  defp decode_trigger(_), do: :error

  defp optional_binary?(value), do: is_nil(value) or is_binary(value)
  defp optional_integer?(value), do: is_nil(value) or is_integer(value)
  defp optional_number?(value), do: is_nil(value) or is_number(value)
end

[base] = System.argv()
Backfill.CI.CredoDiff.run(base, System.fetch_env!("BACKFILL_CREDO_BASELINE"))
