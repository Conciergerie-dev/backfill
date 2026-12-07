# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ExportPath do
  @moduledoc """
  Path safety helpers for locally stored export files.

  Export downloads are intentionally served from disk in dev/local deployments.
  Keep all generated and downloaded paths anchored under the configured export
  base directory so signed URLs cannot be used to reach arbitrary files.
  """

  @default_base_dir "/tmp/exports"

  @doc """
  Returns the configured export base directory.
  """
  def base_dir do
    Application.get_env(:backfill_core, :csv_export_base_dir) ||
      System.get_env("CSV_EXPORTS_PATH") || @default_base_dir
  end

  @doc """
  Writes an export file under the configured export base directory.
  """
  # build_export_path!/2 rejects path components and validates the canonical export root.
  # sobelow_skip ["Traversal.FileModule"]
  def write_export_file!(tenant_id, file_name, content)
      when is_binary(tenant_id) and is_binary(file_name) do
    file_path = build_export_path!(tenant_id, file_name)
    dir = Path.dirname(file_path)

    File.mkdir_p!(dir)
    validate_existing_dir!(dir)
    File.write!(file_path, content, [:exclusive])

    file_path
  end

  @doc """
  Validates that an existing file resolves under an allowed export base dir.
  """
  def validate_existing_file(path) when is_binary(path) do
    if File.regular?(path) do
      with {:ok, real_path} <- canonical_existing_path(path),
           true <- under_allowed_base_dir?(real_path) do
        {:ok, real_path}
      else
        false -> {:error, :invalid_export_path}
        {:error, _reason} -> :not_found
      end
    else
      :not_found
    end
  end

  def validate_existing_file(_), do: :not_found

  defp build_export_path!(tenant_id, file_name) do
    file_name = safe_file_name!(file_name)

    path =
      [base_dir(), tenant_id, file_name]
      |> Path.join()
      |> canonical_path!()

    if under_base_dir?(path, base_dir()) do
      path
    else
      raise ArgumentError, "export path escapes configured export directory"
    end
  end

  defp validate_existing_dir!(dir) do
    with {:ok, real_dir} <- canonical_existing_path(dir),
         true <- under_base_dir?(real_dir, base_dir()) do
      :ok
    else
      false -> raise ArgumentError, "export directory escapes configured export directory"
      {:error, reason} -> raise File.Error, reason: reason, action: "read", path: dir
    end
  end

  defp safe_file_name!(file_name) do
    base_name = Path.basename(file_name)

    if base_name == file_name and base_name not in ["", ".", ".."] do
      base_name
    else
      raise ArgumentError, "invalid export file name"
    end
  end

  defp under_allowed_base_dir?(path) do
    Enum.any?(allowed_base_dirs(), &under_base_dir?(path, &1))
  end

  defp allowed_base_dirs do
    [
      Application.get_env(:backfill_core, :csv_export_base_dir) ||
        System.get_env("CSV_EXPORTS_PATH"),
      @default_base_dir
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp under_base_dir?(path, base_dir) do
    path = canonical_path!(path)
    base_dir = canonical_base_dir(base_dir)

    path == base_dir or String.starts_with?(path, base_dir <> "/")
  end

  defp canonical_base_dir(base_dir) do
    canonical_path!(base_dir)
  end

  defp canonical_existing_path(path) do
    path
    |> Path.expand()
    |> Path.split()
    |> resolve_path(0, false)
  end

  defp canonical_path!(path) do
    case path |> Path.expand() |> Path.split() |> resolve_path(0, true) do
      {:ok, real_path} -> real_path
      {:error, _reason} -> Path.expand(path)
    end
  end

  defp resolve_path(_parts, depth, _allow_missing?) when depth > 32, do: {:error, :eloop}

  defp resolve_path(["/" | parts], depth, allow_missing?),
    do: resolve_components("/", parts, depth, allow_missing?)

  defp resolve_path(parts, depth, allow_missing?),
    do: resolve_components(File.cwd!(), parts, depth, allow_missing?)

  defp resolve_components(path, [], _depth, _allow_missing?), do: {:ok, path}

  defp resolve_components(path, [part | rest], depth, allow_missing?) do
    candidate = Path.join(path, part)

    case File.read_link(candidate) do
      {:ok, target} ->
        target =
          if Path.type(target) == :absolute do
            target
          else
            Path.expand(target, path)
          end

        [target | rest]
        |> Path.join()
        |> Path.split()
        |> resolve_path(depth + 1, allow_missing?)

      {:error, :einval} ->
        resolve_components(candidate, rest, depth, allow_missing?)

      {:error, :enoent} when allow_missing? ->
        {:ok, Path.join([candidate | rest])}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
