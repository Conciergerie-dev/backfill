# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.CsvExportCleanupWorker do
  @moduledoc """
  Cleans up local CSV export artifacts after a retention window.

  This is intended for dev/local storage where `csv_export` writes files to disk.
  S3/remote export storage is handled separately.
  """

  use Oban.Worker, queue: :scheduler, max_attempts: 1, tags: ["maintenance", "exports"]

  require Logger

  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Storage
  alias Backfill.StoragePath

  @default_retention_days 7

  @doc "Retains a former export location until its files have expired, even after config removal."
  def retain_location(tenant_id, config, opts \\ []) do
    config = config || %{}
    base_dir = config |> Map.get("base_dir", "") |> to_string() |> String.trim()
    days = parse_retention_days(config["retention_days"])

    if base_dir == "" do
      :ok
    else
      %{
        "tenant_id" => tenant_id,
        "base_dir" => Path.expand(base_dir),
        "retention_days" => days,
        "root_identity" =>
          Storage.directory_identity(
            Path.expand(base_dir),
            Keyword.get(opts, :expect_files?, true)
          )
      }
      |> new(
        unique: [
          period: :infinity,
          fields: [:worker, :args],
          states: [:available, :scheduled, :executing, :retryable]
        ]
      )
      |> Oban.insert()
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"tenant_id" => tenant_id, "base_dir" => base_dir, "retention_days" => days} = args
      }) do
    current =
      tenant_id
      |> destinations()
      |> Enum.find(fn destination ->
        root =
          (destination.config || %{}) |> Map.get("base_dir", "") |> to_string() |> String.trim()

        root != "" and Path.expand(root) == Path.expand(base_dir)
      end)

    # A retired location may have become the current destination again. Its current
    # retention policy also applies while the destination is disabled.
    days = if current, do: current.config["retention_days"], else: days

    result =
      with :ok <- Storage.verify_directory_identity(base_dir, args["root_identity"]) do
        cleanup_base_dir(tenant_id, base_dir, parse_retention_days(days), DateTime.utc_now())
      end

    case result do
      {:ok, false} -> :ok
      {:ok, true} -> {:snooze, 86_400}
      {:error, _} -> {:snooze, 3_600}
    end
  end

  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()

    tenants = Repo.with_cross_tenant_lookup(fn -> Platform.list_tenants!(authorize?: false) end)

    Enum.each(tenants, fn tenant ->
      cleanup_tenant(tenant.id, now)
    end)

    :ok
  end

  defp cleanup_tenant(tenant_id, now) do
    default_roots =
      [
        Application.get_env(:backfill_core, :csv_export_base_dir),
        System.get_env("CSV_EXPORTS_PATH"),
        "var/exports",
        "/tmp/exports"
      ]
      |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
      |> Enum.map(&%{"base_dir" => &1})

    (Enum.map(destinations(tenant_id), &(&1.config || %{})) ++ default_roots)
    |> Enum.map(fn config ->
      root = config |> Map.get("base_dir", "") |> to_string() |> String.trim()
      Map.put(config, "base_dir", if(root == "", do: "", else: Path.expand(root)))
    end)
    |> Enum.uniq_by(& &1["base_dir"])
    |> Enum.each(fn config ->
      base_dir = config |> Map.get("base_dir") |> to_string() |> String.trim()

      retention_days =
        config
        |> Map.get("retention_days")
        |> parse_retention_days()

      if base_dir == "" do
        Logger.warning("CSV export cleanup skipped (missing base_dir)",
          tenant_id: tenant_id
        )
      else
        cleanup_base_dir(tenant_id, base_dir, retention_days, now)
      end
    end)
  end

  defp destinations(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      Platform.list_all_destinations!(
        tenant: tenant_id,
        authorize?: false,
        query: [filter: [destination_type: "csv_export"]]
      )
    end)
  end

  defp cleanup_base_dir(tenant_id, base_dir, retention_days, now)
       when is_integer(retention_days) and retention_days >= 0 do
    expanded_base = Path.expand(base_dir)

    cutoff = DateTime.add(now, -retention_days * 86_400, :second)

    with false <- expanded_base in ["/", ""],
         {:ok, tenant_dir} <- StoragePath.resolve(expanded_base, [tenant_id]),
         {:ok, files} <- list_files_recursively(tenant_dir),
         {:ok, deleted_count} <- delete_expired_files(files, cutoff),
         {:ok, remaining} <- list_files_recursively(tenant_dir) do
      if deleted_count > 0 do
        Logger.info("CSV export cleanup removed #{deleted_count} file(s)",
          tenant_id: tenant_id,
          base_dir: expanded_base,
          retention_days: retention_days
        )
      end

      {:ok, remaining != []}
    else
      _ ->
        Logger.warning("CSV export cleanup could not safely access the export directory",
          tenant_id: tenant_id,
          base_dir: expanded_base
        )

        {:error, :export_cleanup_unavailable}
    end
  end

  defp delete_expired_files(files, cutoff) do
    Enum.reduce_while(files, {:ok, 0}, fn path, {:ok, count} ->
      case delete_if_expired(path, cutoff) do
        :ok -> {:cont, {:ok, count + 1}}
        :skip -> {:cont, {:ok, count}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp delete_if_expired(path, cutoff) do
    with {:ok, %{type: :regular} = stat} <- File.lstat(path),
         true <- older_than_cutoff?(stat.mtime, cutoff) do
      File.rm(path)
    else
      false -> :skip
      {:error, :enoent} -> :skip
      {:error, reason} -> {:error, reason}
      _ -> {:error, :unsafe_export_path}
    end
  end

  defp parse_retention_days(nil), do: @default_retention_days

  defp parse_retention_days(value) when is_integer(value) and value >= 0, do: value

  defp parse_retention_days(value) when is_binary(value) do
    case Integer.parse(value) do
      {days, ""} when days >= 0 -> days
      _ -> @default_retention_days
    end
  end

  defp parse_retention_days(_), do: @default_retention_days

  defp list_files_recursively(dir) when is_binary(dir) do
    with {:ok, %{type: :directory}} <- File.lstat(dir),
         {:ok, entries} <- File.ls(dir) do
      collect_files(dir, entries)
    else
      {:error, :enoent} -> {:ok, []}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :unsafe_export_path}
    end
  end

  defp collect_files(dir, entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, files} ->
      case expand_entry(dir, entry) do
        {:ok, paths} -> {:cont, {:ok, paths ++ files}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp expand_entry(dir, entry) do
    path = Path.join(dir, entry)

    case File.lstat(path) do
      {:ok, %{type: :directory}} -> list_files_recursively(path)
      {:ok, %{type: :regular}} -> {:ok, [path]}
      {:error, :enoent} -> {:ok, []}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :unsafe_export_path}
    end
  end

  defp older_than_cutoff?(mtime, %DateTime{} = cutoff) do
    case mtime_to_datetime(mtime) do
      {:ok, dt} -> DateTime.compare(dt, cutoff) == :lt
      _ -> false
    end
  end

  defp mtime_to_datetime({{year, month, day}, {hour, minute, second}}) do
    with {:ok, date} <- Date.new(year, month, day),
         {:ok, time} <- Time.new(hour, minute, second),
         {:ok, naive} <- NaiveDateTime.new(date, time) do
      DateTime.from_naive(naive, "Etc/UTC")
    end
  end

  defp mtime_to_datetime(_), do: {:error, :invalid_mtime}
end
