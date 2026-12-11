# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Spreadsheet.Parser do
  @moduledoc """
  Unified spreadsheet parser supporting CSV, XLS, and XLSX files.

  Provides a consistent interface regardless of file format:
  - `preview/2` - Preview first N rows with headers
  - `stream_rows/2` - Stream rows as {row_number, map} tuples

  ## Usage

      # Preview a file (auto-detects format)
      {headers, rows} = Parser.preview("/path/to/file.xlsx")

      # Stream rows from a file
      Parser.stream_rows("/path/to/file.xlsx")
      |> Enum.each(fn {row_num, row_map} ->
        # Process row
      end)

      # Explicitly specify format
      {headers, rows} = Parser.preview(blob, format: :xlsx, source: :binary)
  """

  alias Backfill.Connectors.Csv.Parser, as: CsvParser

  @type format :: :csv | :xlsx | :xls
  @type row :: {pos_integer(), map()}

  @doc """
  Preview first N rows from a spreadsheet file.

  Returns `{headers, rows}` where headers is a list of column names
  and rows is a list of lists containing cell values.

  ## Options

    * `:format` - Explicit format (`:csv`, `:xlsx`, `:xls`). Auto-detected if not provided.
    * `:source` - `:path` (default) or `:binary` for in-memory data.
    * `:limit` - Maximum rows to preview (default: 10).
    * `:sheet` - Sheet name or index for multi-sheet files (default: first sheet).
    * `:has_header_row?` - Whether first row contains headers (default: true).
    * `:header_row` - Which row contains headers (1-based, default: 1). Rows before this are skipped.
    * `:delimiter` - CSV delimiter (default: ","). Only applies to CSV files.

  """
  @spec preview(binary() | String.t(), keyword()) :: {[String.t()], [[any()]]}
  def preview(input, opts \\ []) do
    format = detect_format(input, opts)
    source = Keyword.get(opts, :source, :path)

    case format do
      :csv ->
        preview_csv(input, opts)

      :xlsx ->
        preview_xlsx(input, source, opts)

      :xls ->
        preview_xls(input, source, opts)
    end
  end

  @doc """
  Stream rows from a spreadsheet file.

  Returns a stream of `{row_number, row_map}` tuples where row_map
  is a map of header => value pairs.

  ## Options

    * `:format` - Explicit format (`:csv`, `:xlsx`, `:xls`). Auto-detected if not provided.
    * `:source` - `:path` (default) or `:binary` for in-memory data.
    * `:sheet` - Sheet name or index for multi-sheet files (default: first sheet).
    * `:has_header_row?` - Whether first row contains headers (default: true).
    * `:delimiter` - CSV delimiter (default: ","). Only applies to CSV files.

  """
  @spec stream_rows(binary() | String.t(), keyword()) :: Enumerable.t()
  def stream_rows(input, opts \\ []) do
    format = detect_format(input, opts)
    source = Keyword.get(opts, :source, :path)

    case format do
      :csv ->
        stream_csv(input, opts)

      :xlsx ->
        stream_xlsx(input, source, opts)

      :xls ->
        stream_xls(input, source, opts)
    end
  end

  @doc """
  Preview raw rows without header interpretation.

  Returns a list of rows (each row is a list of cell values).
  Useful for letting users see the raw data and pick which row contains headers.

  ## Options

    * `:format` - Explicit format (`:csv`, `:xlsx`, `:xls`). Auto-detected if not provided.
    * `:source` - `:path` (default) or `:binary` for in-memory data.
    * `:limit` - Maximum rows to return (default: 15).
    * `:sheet` - Sheet name or index for multi-sheet files (default: first sheet).

  """
  @spec raw_preview(binary() | String.t(), keyword()) :: [[any()]]
  def raw_preview(input, opts \\ []) do
    format = detect_format(input, opts)
    source = Keyword.get(opts, :source, :path)
    limit = Keyword.get(opts, :limit, 15)

    case format do
      :csv ->
        raw_preview_csv(input, opts, limit)

      :xlsx ->
        raw_preview_xlsx(input, source, opts, limit)

      :xls ->
        [["Legacy .xls format is not supported. Please convert to .xlsx."]]
    end
  end

  defp raw_preview_csv(input, opts, limit) do
    delimiter = Keyword.get(opts, :delimiter, ",")
    encoding = Keyword.get(opts, :encoding, :utf8)

    # Use the CSV parser in no-header mode to get raw rows
    {_headers, rows} =
      CsvParser.preview(input,
        delimiter: delimiter,
        limit: limit,
        has_header_row?: false,
        encoding: encoding
      )

    rows
  end

  defp raw_preview_xlsx(input, source, opts, limit) do
    sheet = Keyword.get(opts, :sheet)

    with {:ok, package} <- open_xlsx(input, source),
         {:ok, sheet_name} <- resolve_sheet_name(package, sheet),
         {:ok, rows} <- XlsxReader.sheet(package, sheet_name, empty_rows: false) do
      rows
      |> Enum.take(limit)
      |> Enum.map(&normalize_row/1)
    else
      {:error, _reason} -> []
    end
  end

  @doc """
  Returns list of sheet names for multi-sheet files.

  For CSV files, returns `["Sheet1"]`.
  """
  @spec sheet_names(binary() | String.t(), keyword()) :: [String.t()]
  def sheet_names(input, opts \\ []) do
    format = detect_format(input, opts)
    source = Keyword.get(opts, :source, :path)

    case format do
      :csv ->
        ["Sheet1"]

      :xlsx ->
        get_xlsx_sheet_names(input, source)

      :xls ->
        # XLS support is limited - assume single sheet for now
        ["Sheet1"]
    end
  end

  @doc """
  Detect file format from path extension, content, or explicit option.
  """
  @spec detect_format(binary() | String.t(), keyword()) :: format() | :unknown
  def detect_format(input, opts \\ []) do
    case Keyword.get(opts, :format) do
      format when format in [:csv, :xlsx, :xls] ->
        format

      nil ->
        source = Keyword.get(opts, :source, :path)
        detect_format_auto(input, source)
    end
  end

  # CSV Implementation
  # ------------------

  defp preview_csv(input, opts) do
    source = Keyword.get(opts, :source, :path)

    content =
      case source do
        :path -> File.read!(input)
        :binary -> input
      end

    CsvParser.preview(content, opts)
  end

  defp stream_csv(path, opts) do
    CsvParser.stream_rows(path, opts)
  end

  # XLSX Implementation
  # -------------------

  defp preview_xlsx(input, source, opts) do
    limit = Keyword.get(opts, :limit, 10)
    has_header_row? = Keyword.get(opts, :has_header_row?, true)
    header_row = Keyword.get(opts, :header_row, 1)
    sheet = Keyword.get(opts, :sheet)

    with {:ok, package} <- open_xlsx(input, source),
         {:ok, sheet_name} <- resolve_sheet_name(package, sheet),
         {:ok, rows} <- XlsxReader.sheet(package, sheet_name, empty_rows: false) do
      # Skip rows before the header row (header_row is 1-based)
      skip_count = max(header_row - 1, 0)
      rows_after_skip = Enum.drop(rows, skip_count)
      format_preview(rows_after_skip, has_header_row?, limit)
    else
      {:error, _reason} -> {[], []}
    end
  end

  defp stream_xlsx(input, source, opts) do
    has_header_row? = Keyword.get(opts, :has_header_row?, true)
    sheet = Keyword.get(opts, :sheet)
    skip_header_rows = Keyword.get(opts, :skip_header_rows, 0)

    with {:ok, package} <- open_xlsx(input, source),
         {:ok, sheet_name} <- resolve_sheet_name(package, sheet),
         {:ok, rows} <- XlsxReader.sheet(package, sheet_name, empty_rows: false) do
      # Skip rows before the header row (for files with metadata rows at top)
      rows_after_skip = Enum.drop(rows, skip_header_rows)
      rows_to_stream(rows_after_skip, has_header_row?)
    else
      {:error, _} -> []
    end
  end

  defp get_xlsx_sheet_names(input, source) do
    case open_xlsx(input, source) do
      {:ok, package} -> XlsxReader.sheet_names(package)
      {:error, _} -> []
    end
  end

  defp open_xlsx(input, :path), do: XlsxReader.open(input)
  defp open_xlsx(input, :binary), do: XlsxReader.open(input, source: :binary)

  defp resolve_sheet_name(package, nil) do
    case XlsxReader.sheet_names(package) do
      [first | _] -> {:ok, first}
      [] -> {:error, :no_sheets}
    end
  end

  defp resolve_sheet_name(package, sheet) when is_integer(sheet) do
    case Enum.at(XlsxReader.sheet_names(package), sheet) do
      nil -> {:error, :sheet_not_found}
      name -> {:ok, name}
    end
  end

  defp resolve_sheet_name(_package, sheet) when is_binary(sheet) do
    {:ok, sheet}
  end

  # XLS Implementation (legacy format - limited support)
  # ----------------------------------------------------

  defp preview_xls(_input, _source, _opts) do
    # XLS (BIFF) format requires additional library or conversion
    # xlsx_reader only supports .xlsx, not legacy .xls
    {["Error"],
     [
       [
         "Legacy .xls format is not supported. Please open the file in Excel, Google Sheets, or LibreOffice and save as .xlsx, then re-upload."
       ]
     ]}
  end

  defp stream_xls(_input, _source, _opts) do
    # XLS not supported yet
    []
  end

  # Format Detection
  # ----------------

  defp detect_format_auto(input, :path) when is_binary(input) do
    case Path.extname(input) |> String.downcase() do
      ".csv" -> :csv
      ".xlsx" -> :xlsx
      ".xls" -> :xls
      ".txt" -> :csv
      _ -> detect_from_content_type(input)
    end
  end

  defp detect_format_auto(input, :binary) when is_binary(input) do
    # Check magic bytes for XLSX (ZIP signature)
    case input do
      <<"PK", _::binary>> -> :xlsx
      # XLS files start with compound document signature
      <<0xD0, 0xCF, 0x11, 0xE0, _::binary>> -> :xls
      # Default to CSV for plain text
      _ -> :csv
    end
  end

  defp detect_from_content_type(_path) do
    # Could check file content here, default to CSV
    :csv
  end

  # Helpers
  # -------

  defp format_preview([], _has_header?, _limit), do: {[], []}

  defp format_preview([first | rest], true, limit) do
    headers = Enum.map(first, fn h -> h |> to_string() |> String.trim() end)
    rows = rest |> Enum.take(limit) |> Enum.map(&normalize_row/1)
    {headers, rows}
  end

  defp format_preview(rows, false, limit) do
    max_cols =
      rows
      |> Enum.take(limit)
      |> Enum.map(&length/1)
      |> Enum.max(fn -> 0 end)

    headers = Enum.map(1..max_cols//1, &"col_#{&1}")
    preview_rows = rows |> Enum.take(limit) |> Enum.map(&normalize_row/1)
    {headers, preview_rows}
  end

  defp normalize_row(row) do
    Enum.map(row, fn
      nil -> ""
      value when is_binary(value) -> value
      value -> to_string(value)
    end)
  end

  defp rows_to_stream([], _has_header?), do: []

  defp rows_to_stream([header_row | data_rows], true) do
    headers = Enum.map(header_row, fn h -> h |> to_string() |> String.trim() end)

    data_rows
    |> Stream.with_index(1)
    |> Stream.map(fn {row, index} ->
      row_map = map_row_to_headers(headers, row)
      {index, row_map}
    end)
  end

  defp rows_to_stream(rows, false) do
    max_cols =
      rows
      |> Enum.take(10)
      |> Enum.map(&length/1)
      |> Enum.max(fn -> 0 end)

    headers = Enum.map(1..max_cols//1, &"col_#{&1}")

    rows
    |> Stream.with_index(1)
    |> Stream.map(fn {row, index} ->
      row_map = map_row_to_headers(headers, row)
      {index, row_map}
    end)
  end

  defp map_row_to_headers(headers, row) do
    padded_row = row ++ List.duplicate(nil, max(length(headers) - length(row), 0))

    headers
    |> Enum.zip(padded_row)
    |> Map.new(fn {header, value} ->
      {header, normalize_cell_value(value)}
    end)
  end

  defp normalize_cell_value(nil), do: ""
  defp normalize_cell_value(value) when is_binary(value), do: value
  defp normalize_cell_value(%Decimal{} = value), do: Decimal.to_string(value)

  defp normalize_cell_value({year, month, day})
       when is_integer(year) and is_integer(month) and is_integer(day) do
    case Date.new(year, month, day) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _} -> "#{year}-#{month}-#{day}"
    end
  end

  defp normalize_cell_value(%Date{} = date), do: Date.to_iso8601(date)
  defp normalize_cell_value(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt)

  # For numbers (especially floats from XLSX), convert via Decimal to avoid
  # floating point precision artifacts like "336518.240000000000005"
  defp normalize_cell_value(value) when is_float(value) do
    value |> Decimal.from_float() |> Decimal.to_string(:normal)
  end

  defp normalize_cell_value(value) when is_integer(value), do: Integer.to_string(value)
  defp normalize_cell_value(value), do: inspect(value)
end
