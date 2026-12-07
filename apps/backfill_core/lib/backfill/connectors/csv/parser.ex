# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Csv.Parser do
  @moduledoc false

  @default_delimiter ","

  @spec preview(binary(), keyword()) :: {[String.t()], [[String.t()]]}
  def preview(csv_blob, opts \\ []) when is_binary(csv_blob) do
    delimiter = Keyword.get(opts, :delimiter, @default_delimiter)
    limit = Keyword.get(opts, :limit, 10)
    has_header_row? = Keyword.get(opts, :has_header_row?, true)
    header_row = Keyword.get(opts, :header_row, 1)
    encoding = Keyword.get(opts, :encoding, :utf8)

    csv_blob = to_utf8(csv_blob, encoding)

    # Split into lines
    all_lines = String.split(csv_blob, ~r/\r?\n/u, trim: true)

    # Skip rows before the header row (header_row is 1-based)
    skip_count = max(header_row - 1, 0)
    lines_after_skip = Enum.drop(all_lines, skip_count)

    # Take enough lines for preview
    lines = Enum.take(lines_after_skip, if(has_header_row?, do: limit + 1, else: limit))

    case {lines, has_header_row?} do
      {[], _} ->
        {[], []}

      {[first | rest], true} ->
        headers = parse_line(first, delimiter)
        rows = Enum.map(rest, &parse_line(&1, delimiter))
        {headers, rows}

      {rows, false} ->
        parsed = Enum.map(rows, &parse_line(&1, delimiter))
        max_cols = parsed |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)
        headers = Enum.map(1..max_cols, &"col_#{&1}")
        {headers, parsed}
    end
  end

  @spec stream_rows(String.t(), keyword()) :: Enumerable.t()
  def stream_rows(path, opts \\ []) when is_binary(path) do
    delimiter = Keyword.get(opts, :delimiter, @default_delimiter)
    has_header_row? = Keyword.get(opts, :has_header_row?, true)
    skip_header_rows = Keyword.get(opts, :skip_header_rows, 0)
    encoding = Keyword.get(opts, :encoding, :utf8)

    File.stream!(path, [], :line)
    |> Stream.map(&to_utf8(&1, encoding))
    |> Stream.map(&String.trim_trailing(&1, "\n"))
    |> Stream.map(&String.trim_trailing(&1, "\r"))
    |> Stream.reject(&(&1 == ""))
    |> Stream.drop(skip_header_rows)
    |> Stream.transform(nil, fn line, state ->
      case state do
        nil when has_header_row? ->
          headers = parse_line(line, delimiter)
          {[], headers}

        nil ->
          row = parse_line(line, delimiter)
          headers = Enum.map(1..length(row), &"col_#{&1}")
          {[map_row(headers, row, 1)], {headers, 2}}

        {headers, row_number} ->
          row = parse_line(line, delimiter)
          {[map_row(headers, row, row_number)], {headers, row_number + 1}}

        headers when is_list(headers) ->
          row = parse_line(line, delimiter)
          {[map_row(headers, row, 1)], {headers, 2}}
      end
    end)
  end

  defp map_row(headers, row, row_number) do
    row_map =
      headers
      |> Enum.zip(row ++ List.duplicate("", max(length(headers) - length(row), 0)))
      |> Map.new()

    {row_number, row_map}
  end

  @spec parse_line(String.t(), String.t()) :: [String.t()]
  def parse_line(line, delimiter) when is_binary(line) and is_binary(delimiter) do
    delimiter_char = String.to_charlist(delimiter) |> List.first()

    line
    |> String.to_charlist()
    |> do_parse([], [], false, delimiter_char)
    |> Enum.map(&to_string/1)
  end

  defp do_parse([], field_acc, fields, _in_quotes?, _delimiter) do
    fields = [Enum.reverse(field_acc) | fields]
    fields |> Enum.reverse()
  end

  defp do_parse([delimiter | rest], field_acc, fields, false, delimiter) do
    do_parse(rest, [], [Enum.reverse(field_acc) | fields], false, delimiter)
  end

  defp do_parse([?\" | rest], field_acc, fields, false, delimiter) do
    do_parse(rest, field_acc, fields, true, delimiter)
  end

  defp do_parse([?\" | rest], field_acc, fields, true, delimiter) do
    case rest do
      [?\" | tail] -> do_parse(tail, [?\" | field_acc], fields, true, delimiter)
      _ -> do_parse(rest, field_acc, fields, false, delimiter)
    end
  end

  defp do_parse([char | rest], field_acc, fields, in_quotes?, delimiter) do
    do_parse(rest, [char | field_acc], fields, in_quotes?, delimiter)
  end

  defp to_utf8(binary, :utf8) when is_binary(binary), do: binary

  defp to_utf8(binary, encoding) when is_binary(binary) do
    input = encoding_input(encoding)

    case :unicode.characters_to_binary(binary, input, :utf8) do
      {:error, _, _} -> binary
      {:incomplete, _, _} -> binary
      converted -> converted
    end
  end

  defp encoding_input(:latin1), do: :latin1
  defp encoding_input("latin1"), do: :latin1
  defp encoding_input("iso_8859_1"), do: :latin1
  defp encoding_input(:utf8), do: :utf8
  defp encoding_input("utf8"), do: :utf8
  defp encoding_input("utf-8"), do: :utf8
  defp encoding_input(_), do: :utf8
end
