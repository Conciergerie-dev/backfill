# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Csv.ResourceExporter do
  @moduledoc """
  Exports any Ash resource to CSV using its contract module.

  Uses `csv_headers/0` for the header row and `to_csv_row/1` for record
  serialization. Writes the file to the configured export directory and
  returns metadata compatible with the existing download flow.
  """

  alias Backfill.Csv

  @default_base_dir "/tmp/exports"
  @default_max_rows 50_000

  @doc """
  Exports records matching the given Ash query to a CSV file.

  Uses the contract module for headers (`csv_headers/0`) and row serialization
  (`to_csv_row/1`). File names are derived from `contract.table_name/0`.

  Returns `{:ok, export_id, file_name, count}` on success.

  ## Options

    * `:base_dir` — override export directory (default from app config or `/tmp/exports`)
    * `:max_rows` — row cap (default #{@default_max_rows})
    * `:authorize?` — passed through to `Ash.read!/2` (default `false`)
    * `:actor` — passed through to `Ash.read!/2`

  ## Examples

      query = Customer
        |> Ash.Query.for_read(:read, %{}, tenant: tenant_id)
        |> Ash.Query.filter(active == true)

      {:ok, export_id, file_name, count} =
        ResourceExporter.export(Backfill.Contracts.Surface.Customer, query, tenant_id)

  """
  def export(contract, query, tenant_id, opts \\ []) do
    export_id = Ecto.UUID.generate()
    max_rows = Keyword.get(opts, :max_rows, @default_max_rows)
    base_dir = resolve_base_dir(opts)

    table_name = contract.table_name()
    file_name = "#{table_name}_#{export_id}.csv"
    file_path = Path.join([base_dir, tenant_id, file_name])

    File.mkdir_p!(Path.dirname(file_path))

    read_opts =
      opts
      |> Keyword.take([:authorize?, :actor])
      |> Keyword.put_new(:authorize?, false)

    try do
      file = File.open!(file_path, [:write, :utf8])

      try do
        # Write header row
        header_line = Csv.encode_row(contract.csv_headers()) <> "\n"
        IO.write(file, header_line)

        # Read records and write rows
        records =
          query
          |> Ash.Query.limit(max_rows)
          |> Ash.read!(read_opts)

        count =
          records
          |> Enum.reduce(0, fn record, acc ->
            row = contract.to_csv_row(record)
            IO.write(file, Csv.encode_row(row) <> "\n")
            acc + 1
          end)

        {:ok, export_id, file_name, count}
      after
        File.close(file)
      end
    rescue
      error ->
        File.rm(file_path)
        reraise error, __STACKTRACE__
    end
  end

  @doc """
  Exports pre-serialized rows to CSV using explicit headers.

  Each row may be either a map keyed by header name or a list already aligned
  to the supplied header order.
  """
  def export_rows(table_name, headers, rows, tenant_id, opts \\ [])
      when is_binary(table_name) and is_list(headers) and is_list(rows) do
    export_id = Ecto.UUID.generate()
    base_dir = resolve_base_dir(opts)
    file_name = "#{table_name}_#{export_id}.csv"
    file_path = Path.join([base_dir, tenant_id, file_name])

    File.mkdir_p!(Path.dirname(file_path))

    try do
      file = File.open!(file_path, [:write, :utf8])

      try do
        IO.write(file, Csv.encode_row(headers) <> "\n")

        count =
          Enum.reduce(rows, 0, fn row, acc ->
            values =
              case row do
                %{} -> Enum.map(headers, &Map.get(row, &1))
                list when is_list(list) -> list
              end

            IO.write(file, Csv.encode_row(values) <> "\n")
            acc + 1
          end)

        {:ok, export_id, file_name, count}
      after
        File.close(file)
      end
    rescue
      error ->
        File.rm(file_path)
        reraise error, __STACKTRACE__
    end
  end

  @doc """
  Returns candidate file paths for a given export, following the same
  convention as `Backfill.Connectors.Csv.Exports.file_paths_for_export_id/3`.
  """
  def file_paths_for_export(tenant_id, export_id, table_name, opts \\ []) do
    file_name = Keyword.get(opts, :file_name) || "#{table_name}_#{export_id}.csv"

    [Keyword.get(opts, :base_dir), configured_base_dir(), @default_base_dir]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.map(&Path.join([&1, tenant_id, file_name]))
  end

  defp resolve_base_dir(opts) do
    Keyword.get(opts, :base_dir) || configured_base_dir() || @default_base_dir
  end

  defp configured_base_dir do
    Application.get_env(:backfill_core, :csv_export_base_dir) ||
      System.get_env("CSV_EXPORTS_PATH")
  end
end
