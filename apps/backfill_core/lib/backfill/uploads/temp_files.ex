# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads.TempFiles do
  @moduledoc """
  Owns short-lived plaintext download copies on each application node.

  Callers receive an opaque path only inside `with_file/3`. Files are removed on
  return, exception, or caller death. After a VM interruption, unowned files older
  than one hour are removed at startup and hourly. Only this private namespace is
  eligible; legacy untracked files require operator review.
  """
  use GenServer

  import Bitwise, only: [band: 2]
  require Logger

  @max_age_seconds 3_600
  @cleanup_interval :timer.hours(1)
  @cleanup_batch 1_000
  @managed_name ~r/\A[0-9a-f]{32}\.blob\z/

  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc "Runs a callback with a private local copy, then removes only that copy."
  def with_file(bytes, fun, server \\ __MODULE__) when is_binary(bytes) and is_function(fun, 1) do
    {:ok, path} = GenServer.call(server, :allocate)

    try do
      File.write!(path, bytes)
      fun.(path)
    after
      :ok = GenServer.call(server, {:release, path})
    end
  end

  @doc "Runs a bounded abandoned-file sweep on this node; live callers are excluded."
  def cleanup(server \\ __MODULE__), do: GenServer.call(server, :cleanup, 30_000)

  @impl true
  def init(opts) do
    root =
      Keyword.get_lazy(opts, :root, fn ->
        Application.get_env(:backfill_core, :upload_temp_path) ||
          System.get_env("UPLOAD_TEMP_PATH") ||
          Path.join(System.tmp_dir!(), "backfill-upload-blobs")
      end)
      |> Path.expand()

    case prepare_root(root) do
      :ok ->
        send(self(), :cleanup)
        {:ok, %{root: root, files: %{}, refs: %{}}}

      {:error, reason} ->
        {:stop, {:unsafe_upload_temp_directory, reason}}
    end
  end

  @impl true
  def handle_call(:allocate, {owner, _tag}, state) do
    path =
      Path.join(state.root, Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> ".blob")

    case create_private_file(path) do
      :ok ->
        ref = Process.monitor(owner)
        files = Map.put(state.files, path, {owner, ref})
        refs = Map.put(state.refs, ref, path)
        {:reply, {:ok, path}, %{state | files: files, refs: refs}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:release, path}, {owner, _tag}, state) do
    case Map.get(state.files, path) do
      {^owner, ref} ->
        Process.demonitor(ref, [:flush])
        result = remove_file(path)
        {:reply, result, forget_file(state, path, ref)}

      _ ->
        {:reply, {:error, :not_file_owner}, state}
    end
  end

  def handle_call(:cleanup, _from, state) do
    {:reply, sweep(state), state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _owner, _reason}, state) do
    case Map.fetch(state.refs, ref) do
      {:ok, path} ->
        remove_file(path)
        {:noreply, forget_file(state, path, ref)}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info(:cleanup, state) do
    case sweep(state) do
      {:ok, _removed} -> :ok
      {:error, reason} -> Logger.error("Upload scratch cleanup failed", reason: inspect(reason))
    end

    Process.send_after(self(), :cleanup, @cleanup_interval)
    {:noreply, state}
  end

  defp prepare_root(root) do
    case File.mkdir(root) do
      :ok -> File.chmod(root, 0o700)
      {:error, :eexist} -> verify_root(root)
      {:error, reason} -> {:error, reason}
    end
  end

  defp verify_root(root) do
    case File.lstat(root) do
      {:ok, %{type: :directory, access: :read_write, mode: mode}}
      when band(mode, 0o777) == 0o700 ->
        :ok

      _ ->
        {:error, :not_private_directory}
    end
  end

  defp create_private_file(path) do
    case File.open(path, [:write, :binary, :exclusive]) do
      {:ok, file} ->
        result = File.chmod(path, 0o600)
        File.close(file)
        if result != :ok, do: File.rm(path)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp forget_file(state, path, ref) do
    %{state | files: Map.delete(state.files, path), refs: Map.delete(state.refs, ref)}
  end

  defp sweep(state) do
    with :ok <- verify_root(state.root), {:ok, names} <- File.ls(state.root) do
      remove_abandoned_files(state, names)
    end
  end

  defp remove_abandoned_files(state, names) do
    cutoff = System.os_time(:second) - @max_age_seconds

    names
    |> Enum.filter(&Regex.match?(@managed_name, &1))
    |> Enum.map(&Path.join(state.root, &1))
    |> Enum.reject(&Map.has_key?(state.files, &1))
    |> Enum.filter(&expired_regular_file?(&1, cutoff))
    |> Enum.take(@cleanup_batch)
    |> Enum.reduce_while({:ok, 0}, fn path, {:ok, count} ->
      case remove_file(path) do
        :ok -> {:cont, {:ok, count + 1}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp expired_regular_file?(path, cutoff) do
    case File.lstat(path, time: :posix) do
      {:ok, %{type: :regular, links: 1, mtime: mtime}} -> mtime <= cutoff
      _ -> false
    end
  end

  defp remove_file(path) do
    case File.rm(path) do
      :ok ->
        :ok

      {:error, :enoent} ->
        :ok

      {:error, reason} = error ->
        Logger.error("Upload scratch file could not be removed", reason: inspect(reason))
        error
    end
  end
end
