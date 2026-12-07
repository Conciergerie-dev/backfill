# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.StoragePath do
  @moduledoc "Private storage paths: reject traversal and symlinks, including existing ancestors."

  @doc "Returns a path beneath root, rejecting unsafe components and symlink ancestors."
  def resolve(root, parts) do
    valid? =
      Enum.all?(parts, fn part ->
        is_binary(part) and part != "" and Path.type(part) == :relative and
          not String.contains?(part, ["\\", <<0>>]) and
          Enum.all?(String.split(part, "/"), &(&1 not in ["", ".", ".."]))
      end)

    if valid? do
      path = Path.join([Path.expand(root) | parts])
      path |> Path.split() |> walk("/")
    else
      {:error, :invalid_storage_path}
    end
  end

  defp walk([], path), do: {:ok, path}

  defp walk([part | rest], parent) do
    path = Path.join(parent, part)

    case File.lstat(path) do
      {:ok, %{type: :symlink}} -> {:error, :invalid_storage_path}
      {:ok, _} -> walk(rest, path)
      {:error, :enoent} -> {:ok, Path.join([path | rest])}
      {:error, reason} -> {:error, reason}
    end
  end
end
