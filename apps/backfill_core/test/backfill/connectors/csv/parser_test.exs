# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Csv.ParserTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Csv.Parser

  test "preview parses headers and rows" do
    csv = "a,b\n1,2\n"

    assert {["a", "b"], [["1", "2"]]} =
             Parser.preview(csv, delimiter: ",", limit: 10, has_header_row?: true)
  end

  test "parse_line handles quoted values and escaped quotes" do
    assert ["a,b", "c"] = Parser.parse_line(~s/"a,b",c/, ",")
    assert ["a\"b", "c"] = Parser.parse_line(~s/"a""b",c/, ",")
  end

  describe "preview with header_row option" do
    test "header_row: 1 uses first row as headers (default)" do
      csv = "a,b\n1,2\n3,4\n"

      {headers, rows} = Parser.preview(csv, header_row: 1)

      assert headers == ["a", "b"]
      assert rows == [["1", "2"], ["3", "4"]]
    end

    test "header_row: 2 skips first row and uses second row as headers" do
      csv = "metadata\na,b\n1,2\n3,4\n"

      {headers, rows} = Parser.preview(csv, header_row: 2)

      assert headers == ["a", "b"]
      assert rows == [["1", "2"], ["3", "4"]]
    end

    test "header_row: 3 skips first two rows and uses third row as headers" do
      csv = "title\nsubtitle\na,b,c\n1,2,3\n4,5,6\n"

      {headers, rows} = Parser.preview(csv, header_row: 3)

      assert headers == ["a", "b", "c"]
      assert rows == [["1", "2", "3"], ["4", "5", "6"]]
    end

    test "respects limit when header_row is specified" do
      csv = "skip\nheader1,header2\nrow1a,row1b\nrow2a,row2b\nrow3a,row3b\n"

      {headers, rows} = Parser.preview(csv, header_row: 2, limit: 2)

      assert headers == ["header1", "header2"]
      assert rows == [["row1a", "row1b"], ["row2a", "row2b"]]
    end
  end

  # ===========================================================================
  # preview/2 — edge cases
  # ===========================================================================

  describe "preview/2 edge cases" do
    test "returns empty headers and rows for empty input" do
      assert {[], []} = Parser.preview("")
    end

    test "handles no-header mode by generating column names" do
      csv = "1,2,3\n4,5,6\n"

      {headers, rows} = Parser.preview(csv, has_header_row?: false, limit: 10)

      assert headers == ["col_1", "col_2", "col_3"]
      assert rows == [["1", "2", "3"], ["4", "5", "6"]]
    end

    test "handles tab delimiter" do
      csv = "a\tb\n1\t2\n"

      {headers, rows} = Parser.preview(csv, delimiter: "\t")

      assert headers == ["a", "b"]
      assert rows == [["1", "2"]]
    end

    test "handles semicolon delimiter" do
      csv = "a;b;c\n1;2;3\n"

      {headers, rows} = Parser.preview(csv, delimiter: ";")

      assert headers == ["a", "b", "c"]
      assert rows == [["1", "2", "3"]]
    end

    test "handles header-only file (no data rows)" do
      csv = "a,b,c\n"

      {headers, rows} = Parser.preview(csv)

      assert headers == ["a", "b", "c"]
      assert rows == []
    end

    test "handles rows with fewer columns than header" do
      csv = "a,b,c\n1\n"

      {headers, rows} = Parser.preview(csv)

      assert headers == ["a", "b", "c"]
      assert rows == [["1"]]
    end

    test "respects limit parameter" do
      csv = "h1,h2\n1,2\n3,4\n5,6\n7,8\n"

      {_headers, rows} = Parser.preview(csv, limit: 2)

      assert length(rows) == 2
    end
  end

  # ===========================================================================
  # parse_line/2 — comprehensive
  # ===========================================================================

  describe "parse_line/2" do
    test "parses simple comma-separated values" do
      assert ["a", "b", "c"] = Parser.parse_line("a,b,c", ",")
    end

    test "parses empty fields" do
      assert ["a", "", "c"] = Parser.parse_line("a,,c", ",")
    end

    test "handles trailing comma" do
      assert ["a", "b", ""] = Parser.parse_line("a,b,", ",")
    end

    test "handles single value" do
      assert ["hello"] = Parser.parse_line("hello", ",")
    end

    test "handles empty line" do
      assert [""] = Parser.parse_line("", ",")
    end

    test "handles quoted values with commas" do
      assert ["hello, world", "test"] = Parser.parse_line(~s("hello, world",test), ",")
    end

    test "handles escaped quotes within quoted values" do
      assert [~s(she said "hi"), "ok"] = Parser.parse_line(~s("she said ""hi""",ok), ",")
    end

    test "handles tab delimiter" do
      assert ["a", "b"] = Parser.parse_line("a\tb", "\t")
    end
  end

  # ===========================================================================
  # stream_rows/2
  # ===========================================================================

  describe "stream_rows/2" do
    test "streams rows from a CSV file" do
      path = write_temp_csv("name,age\nAlice,30\nBob,25\n")

      rows = Parser.stream_rows(path) |> Enum.to_list()

      assert length(rows) == 2
      assert {1, %{"name" => "Alice", "age" => "30"}} = Enum.at(rows, 0)
      assert {2, %{"name" => "Bob", "age" => "25"}} = Enum.at(rows, 1)
    end

    test "stream_rows handles no-header mode" do
      path = write_temp_csv("1,2,3\n4,5,6\n")

      rows = Parser.stream_rows(path, has_header_row?: false) |> Enum.to_list()

      assert length(rows) == 2
      assert {1, %{"col_1" => "1", "col_2" => "2", "col_3" => "3"}} = Enum.at(rows, 0)
    end

    test "stream_rows skips header rows" do
      path = write_temp_csv("metadata row\nname,age\nAlice,30\n")

      rows = Parser.stream_rows(path, skip_header_rows: 1) |> Enum.to_list()

      assert length(rows) == 1
      assert {1, %{"name" => "Alice", "age" => "30"}} = Enum.at(rows, 0)
    end

    test "stream_rows handles empty file" do
      path = write_temp_csv("")

      rows = Parser.stream_rows(path) |> Enum.to_list()

      assert rows == []
    end

    test "stream_rows handles rows with fewer columns than headers" do
      path = write_temp_csv("a,b,c\n1\n")

      rows = Parser.stream_rows(path) |> Enum.to_list()

      assert length(rows) == 1
      {1, row} = hd(rows)
      assert row["a"] == "1"
      assert row["b"] == ""
      assert row["c"] == ""
    end
  end

  defp write_temp_csv(content) do
    path =
      Path.join(
        System.tmp_dir!(),
        "parser_test_#{System.unique_integer([:positive])}.csv"
      )

    File.write!(path, content)
    path
  end
end
