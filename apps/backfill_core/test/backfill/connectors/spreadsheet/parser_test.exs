# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Spreadsheet.ParserTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Spreadsheet.Parser

  describe "detect_format/2" do
    test "detects CSV from file extension" do
      assert Parser.detect_format("/path/to/file.csv") == :csv
      assert Parser.detect_format("/path/to/file.CSV") == :csv
    end

    test "detects XLSX from file extension" do
      assert Parser.detect_format("/path/to/file.xlsx") == :xlsx
      assert Parser.detect_format("/path/to/file.XLSX") == :xlsx
    end

    test "detects XLS from file extension" do
      assert Parser.detect_format("/path/to/file.xls") == :xls
      assert Parser.detect_format("/path/to/file.XLS") == :xls
    end

    test "detects TXT as CSV" do
      assert Parser.detect_format("/path/to/file.txt") == :csv
    end

    test "allows explicit format override" do
      assert Parser.detect_format("/path/to/file.csv", format: :xlsx) == :xlsx
    end

    test "detects XLSX from magic bytes (ZIP signature)" do
      xlsx_magic = <<"PK", 0x03, 0x04, "rest of content">>
      assert Parser.detect_format(xlsx_magic, source: :binary) == :xlsx
    end

    test "detects XLS from magic bytes (compound document)" do
      xls_magic = <<0xD0, 0xCF, 0x11, 0xE0, "rest of content">>
      assert Parser.detect_format(xls_magic, source: :binary) == :xls
    end

    test "defaults to CSV for plain text binary" do
      csv_content = "name,email\nJohn,john@example.com"
      assert Parser.detect_format(csv_content, source: :binary) == :csv
    end
  end

  describe "preview/2 with CSV" do
    test "parses CSV content with headers" do
      csv = """
      name,email,amount
      John,john@example.com,100
      Jane,jane@example.com,200
      """

      {headers, rows} = Parser.preview(csv, format: :csv, source: :binary)

      assert headers == ["name", "email", "amount"]
      assert length(rows) == 2
      assert Enum.at(rows, 0) == ["John", "john@example.com", "100"]
      assert Enum.at(rows, 1) == ["Jane", "jane@example.com", "200"]
    end

    test "respects limit option" do
      csv = """
      name,email
      John,john@example.com
      Jane,jane@example.com
      Bob,bob@example.com
      """

      {_headers, rows} = Parser.preview(csv, format: :csv, source: :binary, limit: 1)
      assert length(rows) == 1
    end

    test "handles CSV without header row" do
      csv = """
      John,john@example.com,100
      Jane,jane@example.com,200
      """

      {headers, rows} = Parser.preview(csv, format: :csv, source: :binary, has_header_row?: false)

      assert headers == ["col_1", "col_2", "col_3"]
      assert length(rows) == 2
    end

    test "handles empty CSV" do
      {headers, rows} = Parser.preview("", format: :csv, source: :binary)
      assert headers == []
      assert rows == []
    end
  end

  describe "stream_rows/2 with CSV" do
    test "streams CSV rows as tuples with row numbers" do
      csv_content = """
      name,email,amount
      John,john@example.com,100
      Jane,jane@example.com,200
      """

      # Write to temp file for path-based streaming
      path = Path.join(System.tmp_dir!(), "test_stream_#{:rand.uniform(100_000)}.csv")
      File.write!(path, csv_content)

      try do
        rows = Parser.stream_rows(path, format: :csv) |> Enum.to_list()

        assert length(rows) == 2

        {row_num_1, row_map_1} = Enum.at(rows, 0)
        assert row_num_1 == 1
        assert row_map_1["name"] == "John"
        assert row_map_1["email"] == "john@example.com"
        assert row_map_1["amount"] == "100"

        {row_num_2, row_map_2} = Enum.at(rows, 1)
        assert row_num_2 == 2
        assert row_map_2["name"] == "Jane"
      after
        File.rm(path)
      end
    end
  end

  describe "stream_rows/2 with XLSX" do
    @tag :tmp_dir
    test "renders a date cell as an ISO date", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "dates.xlsx")

      sheet = %Elixlsx.Sheet{
        name: "Sheet1",
        rows: [["date"], [[{{2026, 12, 11}, {0, 0, 0}}, yyyymmdd: true]]]
      }

      {:ok, _} = Elixlsx.write_to(%Elixlsx.Workbook{sheets: [sheet]}, path)

      assert [{1, row}] = path |> Parser.stream_rows() |> Enum.to_list()
      assert row == %{"date" => "2026-12-11"}
    end
  end

  describe "sheet_names/2" do
    test "returns Sheet1 for CSV" do
      assert Parser.sheet_names("/path/to/file.csv") == ["Sheet1"]
    end
  end
end
