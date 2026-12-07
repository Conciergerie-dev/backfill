# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Diff do
  @moduledoc """
  Git diff helpers for scoping harness checks to changed files.
  """

  @doc """
  Returns the git repository root directory.
  """
  @spec repo_root(String.t() | nil) :: {:ok, String.t()} | {:error, String.t()}
  def repo_root(cwd \\ nil) do
    opts = if cwd, do: [cd: cwd], else: []

    case System.cmd("git", ["rev-parse", "--show-toplevel"], opts ++ [stderr_to_stdout: true]) do
      {path, 0} -> {:ok, String.trim(path)}
      {err, _} -> {:error, "Not a git repository: #{String.trim(err)}"}
    end
  end

  @doc """
  Returns changed `.ex` files relative to the repo root.

  Modes:
  - `:unstaged` — uncommitted, unstaged changes
  - `:staged` — staged changes (git add)
  - `{:base, ref}` — changes since diverging from `ref`
  """
  @spec changed_files(:unstaged | :staged | {:base, String.t()}, String.t() | nil) ::
          {:ok, [String.t()]} | {:error, String.t()}
  def changed_files(mode, cwd \\ nil) do
    with {:ok, _root} <- repo_root(cwd) do
      args = diff_args(mode)
      opts = if cwd, do: [cd: cwd], else: []

      case System.cmd("git", args, opts ++ [stderr_to_stdout: true]) do
        {output, 0} ->
          files =
            output
            |> String.split("\n", trim: true)
            |> Enum.filter(&String.ends_with?(&1, ".ex"))

          {:ok, files}

        {err, _} ->
          {:error, "git diff failed: #{String.trim(err)}"}
      end
    end
  end

  defp diff_args(:unstaged), do: ["diff", "--name-only"]
  defp diff_args(:staged), do: ["diff", "--cached", "--name-only"]
  defp diff_args({:base, ref}), do: ["diff", "--name-only", "#{ref}...HEAD"]
end
