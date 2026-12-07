# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Storage.Deletion do
  @moduledoc false

  alias Backfill.StoragePath

  # Refuse symlinks at every level. A failed erasure retains its durable manifest.
  def remove_directory(path) do
    case File.lstat(path) do
      {:error, :enoent} -> :ok
      {:ok, %{type: :directory}} -> remove_children(path)
      {:ok, %{type: :regular}} -> File.rm(path)
      {:ok, _} -> {:error, :unsafe_storage_path}
      error -> error
    end
  end

  defp remove_children(path) do
    with {:ok, children} <- File.ls(path),
         :ok <-
           Enum.reduce_while(children, :ok, fn name, :ok ->
             remove_child(path, name)
           end) do
      File.rmdir(path)
    end
  end

  defp remove_child(path, name) do
    with {:ok, child} <- StoragePath.resolve(path, [name]),
         :ok <- remove_directory(child) do
      {:cont, :ok}
    else
      error -> {:halt, error}
    end
  end
end
