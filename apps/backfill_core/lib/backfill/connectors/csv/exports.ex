# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Csv.Exports do
  @moduledoc """
  Synchronous CSV export for journal entries.

  Writes CSV files directly to disk using `File.write!`.
  """

  @default_base_dir "/tmp/exports"

  # Standard FP&A dimension columns included in CSV exports
  @dimension_columns ~w(class location project cost_center region segment channel)

  @doc """
  Default export filename used by `export_journal_entries!/3`.
  """
  def file_name_for_export_id(export_id) when is_binary(export_id) do
    "journal_entries_export_#{export_id}.csv"
  end

  @doc """
  Returns candidate file paths for a given export id.

  Intended for download endpoints so we can support both a configured base dir
  and the fallback default dir.
  """
  def file_paths_for_export_id(tenant_id, export_id, opts \\ [])
      when is_binary(tenant_id) and is_binary(export_id) do
    file_name = Keyword.get(opts, :file_name) || file_name_for_export_id(export_id)

    base_dirs =
      [
        Keyword.get(opts, :base_dir),
        configured_base_dir(),
        @default_base_dir
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    Enum.map(base_dirs, fn base_dir ->
      Path.join([base_dir, tenant_id, file_name])
    end)
  end

  @doc """
  Returns the first existing export file path, or `nil` if none exist yet.
  """
  def find_existing_file_path(tenant_id, export_id, opts \\ [])
      when is_binary(tenant_id) and is_binary(export_id) do
    tenant_id
    |> file_paths_for_export_id(export_id, opts)
    |> Enum.find(&File.exists?/1)
  end

  @doc """
  Exports journal entries to a CSV file synchronously.

  Returns `{export_id, file_path, count}`.
  """
  def export_journal_entries!(tenant, entries, opts \\ [])

  def export_journal_entries!(tenant, entries, opts) when is_list(entries) do
    export_id = Ecto.UUID.generate()

    tenant_id = resolve_tenant_id(tenant)
    base_dir = Keyword.get(opts, :base_dir) || configured_base_dir() || @default_base_dir

    file_name = Keyword.get(opts, :file_name) || file_name_for_export_id(export_id)
    file_path = Path.join([base_dir, tenant_id, file_name])

    csv_content = build_csv(entries)
    count = length(entries)

    File.mkdir_p!(Path.dirname(file_path))
    File.write!(file_path, csv_content)

    {export_id, file_path, count}
  end

  @doc """
  Exports account register transactions to a CSV file synchronously.

  Takes flat transaction maps from `AccountBalance.transactions_by_id`.
  Returns `{export_id, file_path, count}`.
  """
  def export_account_register!(tenant, transactions, opts \\ [])

  def export_account_register!(tenant, transactions, opts) when is_list(transactions) do
    export_id = Ecto.UUID.generate()

    tenant_id = resolve_tenant_id(tenant)
    base_dir = Keyword.get(opts, :base_dir) || configured_base_dir() || @default_base_dir

    file_name =
      Keyword.get(opts, :file_name) || "account_register_export_#{export_id}.csv"

    file_path = Path.join([base_dir, tenant_id, file_name])

    functional_currency =
      Keyword.get(opts, :functional_currency) ||
        case tenant do
          %{functional_currency: currency} -> currency
          _ -> nil
        end

    csv_content = build_register_csv(transactions, functional_currency)
    count = length(transactions)

    File.mkdir_p!(Path.dirname(file_path))
    File.write!(file_path, csv_content)

    {export_id, file_path, count}
  end

  defp build_register_csv(transactions, functional_currency) do
    header = register_csv_headers()
    rows = Enum.map(transactions, &format_register_row(&1, functional_currency))
    IO.iodata_to_binary([header | rows])
  end

  defp register_csv_headers do
    [
      "date",
      "entry_number",
      "memo",
      "status",
      "debit_amount",
      "credit_amount",
      "running_balance",
      "transaction_currency",
      "functional_currency",
      "functional_debit_amount",
      "functional_credit_amount",
      "functional_running_balance"
    ]
    |> Enum.join(",")
    |> Kernel.<>("\n")
  end

  defp format_register_row(txn, functional_currency) do
    [
      escape_csv(to_string(txn.entry_date || "")),
      escape_csv(to_string(txn.entry_number || "")),
      escape_csv(to_string(first_present(txn, [:line_memo, :entry_memo], ""))),
      escape_csv(to_string(txn.entry_status || "")),
      escape_csv(
        decimal_to_string(first_present(txn, [:transaction_debit_amount, :debit_amount]))
      ),
      escape_csv(
        decimal_to_string(first_present(txn, [:transaction_credit_amount, :credit_amount]))
      ),
      escape_csv(decimal_to_string(txn.running_balance)),
      escape_csv(to_string(first_present(txn, [:transaction_currency], ""))),
      escape_csv(to_string(functional_currency || "")),
      escape_csv(
        decimal_to_string(first_present(txn, [:functional_debit_amount, :debit_amount]))
      ),
      escape_csv(
        decimal_to_string(first_present(txn, [:functional_credit_amount, :credit_amount]))
      ),
      escape_csv(decimal_to_string(txn.running_balance))
    ]
    |> Enum.join(",")
    |> Kernel.<>("\n")
  end

  defp first_present(map, keys, default \\ nil) do
    Enum.find_value(keys, default, &Map.get(map, &1))
  end

  defp resolve_tenant_id(%{id: id}) when is_binary(id), do: id
  defp resolve_tenant_id(id) when is_binary(id), do: id

  defp build_csv(entries) do
    header = csv_headers()
    rows = Enum.flat_map(entries, &entry_rows/1)
    IO.iodata_to_binary([header | rows])
  end

  defp entry_rows(entry) do
    lines = entry.lines || []

    Enum.map(lines, fn line ->
      format_csv_row(entry, line)
    end)
  end

  defp csv_headers do
    base_headers = [
      "entry_date",
      "memo",
      "account_code",
      "debit_amount",
      "credit_amount",
      "currency",
      "functional_currency",
      "primary_transaction_currency",
      "currency_schema_version",
      "currency_conversion_status",
      "transaction_currency",
      "transaction_debit_amount",
      "transaction_credit_amount",
      "line_functional_currency",
      "functional_debit_amount",
      "functional_credit_amount",
      "exchange_rate",
      "exchange_rate_date",
      "exchange_rate_source",
      "valuation_basis",
      "description"
    ]

    (base_headers ++ @dimension_columns)
    |> Enum.join(",")
    |> Kernel.<>("\n")
  end

  defp format_csv_row(entry, line) do
    dimensions = extract_line_dimensions(line)

    base_values = [
      csv_string(entry, :entry_date),
      csv_string(entry, :memo),
      csv_string(line, :account_code),
      csv_decimal(line, :debit_amount),
      csv_decimal(line, :credit_amount),
      csv_string(entry, :currency),
      csv_string(entry, :functional_currency),
      csv_string(entry, :primary_transaction_currency),
      csv_string(entry, :currency_schema_version),
      csv_string(entry, :currency_conversion_status),
      csv_string(line, :transaction_currency),
      csv_decimal(line, :transaction_debit_amount),
      csv_decimal(line, :transaction_credit_amount),
      csv_string(line, :functional_currency),
      csv_decimal(line, :functional_debit_amount),
      csv_decimal(line, :functional_credit_amount),
      csv_decimal(line, :exchange_rate),
      csv_string(line, :exchange_rate_date),
      csv_string(line, :exchange_rate_source),
      csv_string(line, :valuation_basis),
      csv_string(line, :memo)
    ]

    dimension_values =
      Enum.map(@dimension_columns, fn key ->
        escape_csv(Map.get(dimensions, key, ""))
      end)

    (base_values ++ dimension_values)
    |> Enum.join(",")
    |> Kernel.<>("\n")
  end

  defp extract_line_dimensions(line) do
    case Map.get(line, :dimensions) || Map.get(line, "dimensions") do
      dims when is_map(dims) -> dims
      _ -> %{}
    end
  end

  defp decimal_to_string(nil), do: ""
  defp decimal_to_string(%Decimal{} = d), do: Decimal.to_string(d)
  defp decimal_to_string(other), do: to_string(other)

  defp line_value(value, field), do: Map.get(value, field) || Map.get(value, to_string(field))

  defp csv_string(value, field),
    do: escape_csv(to_string(line_value(value, field) || ""))

  defp csv_decimal(value, field),
    do: escape_csv(decimal_to_string(line_value(value, field)))

  defp escape_csv(value), do: Backfill.Csv.escape(value)

  defp configured_base_dir do
    Application.get_env(:backfill_core, :csv_export_base_dir)
  end
end
