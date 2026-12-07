# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Csv.TransformerUtilsTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Csv.TransformerUtils

  describe "parse_datetime_auto/1" do
    test "parses ISO8601 datetime" do
      result = TransformerUtils.parse_datetime_auto("2024-05-08T10:30:00Z")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses ISO8601 date" do
      result = TransformerUtils.parse_datetime_auto("2024-05-08")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses US MDY format (MM/DD/YYYY)" do
      result = TransformerUtils.parse_datetime_auto("05/08/2024")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "detects DMY when day > 12" do
      # 25/12/2024 can only be Dec 25, not month 25
      result = TransformerUtils.parse_datetime_auto("25/12/2024")
      assert %DateTime{year: 2024, month: 12, day: 25} = result
    end

    test "detects MDY when second segment > 12" do
      # 05/25/2024 can only be May 25, not day 5 month 25
      result = TransformerUtils.parse_datetime_auto("05/25/2024")
      assert %DateTime{year: 2024, month: 5, day: 25} = result
    end

    test "defaults to MDY for ambiguous dates" do
      # 01/02/2024 is ambiguous - defaults to Jan 2 (MDY)
      result = TransformerUtils.parse_datetime_auto("01/02/2024")
      assert %DateTime{year: 2024, month: 1, day: 2} = result
    end

    test "handles single-digit month and day" do
      result = TransformerUtils.parse_datetime_auto("5/8/2024")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles dash separators" do
      result = TransformerUtils.parse_datetime_auto("05-08-2024")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles YMD format (YYYY/MM/DD)" do
      result = TransformerUtils.parse_datetime_auto("2024/05/08")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles two-digit year" do
      result = TransformerUtils.parse_datetime_auto("05/08/24")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "returns nil for invalid date" do
      assert is_nil(TransformerUtils.parse_datetime_auto("not-a-date"))
      assert is_nil(TransformerUtils.parse_datetime_auto(""))
      assert is_nil(TransformerUtils.parse_datetime_auto(nil))
    end

    test "returns nil for impossible dates" do
      assert is_nil(TransformerUtils.parse_datetime_auto("13/32/2024"))
    end

    test "handles DateTime struct from XLSX parsing" do
      dt = ~U[2024-05-08 00:00:00Z]
      result = TransformerUtils.parse_datetime_auto(dt)
      assert result == dt
    end

    test "handles Date struct from XLSX parsing" do
      date = ~D[2024-05-08]
      result = TransformerUtils.parse_datetime_auto(date)
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles NaiveDateTime struct from XLSX parsing" do
      naive = ~N[2024-05-08 10:30:00]
      result = TransformerUtils.parse_datetime_auto(naive)
      assert %DateTime{year: 2024, month: 5, day: 8, hour: 10, minute: 30} = result
    end

    test "handles Excel date serial number (integer)" do
      # Excel serial 45420 = 2024-05-08 (days since 1899-12-30)
      result = TransformerUtils.parse_datetime_auto(45420)
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles Excel date serial number (float)" do
      # Excel often stores dates as floats with time component
      result = TransformerUtils.parse_datetime_auto(45420.5)
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles common Excel date serial numbers" do
      # Day 1 = 1899-12-31 (but accounting for Excel's 1900 leap year bug)
      # 1 = 1899-12-31
      result = TransformerUtils.parse_datetime_auto(1)
      assert %DateTime{year: 1899, month: 12, day: 31} = result

      # 44927 = 2023-01-01
      result = TransformerUtils.parse_datetime_auto(44927)
      assert %DateTime{year: 2023, month: 1, day: 1} = result
    end

    test "handles string representations of Excel serial numbers" do
      # SpreadsheetParser converts integers to strings
      # "45420" should be parsed as Excel serial for 2024-05-08
      result = TransformerUtils.parse_datetime_auto("45420")
      assert %DateTime{year: 2024, month: 5, day: 8} = result

      # "44927" = 2023-01-01
      result = TransformerUtils.parse_datetime_auto("44927")
      assert %DateTime{year: 2023, month: 1, day: 1} = result
    end

    test "handles float string representations of Excel serial numbers" do
      # XLSX often stores integers as floats, so we get "45420.0"
      result = TransformerUtils.parse_datetime_auto("45420.0")
      assert %DateTime{year: 2024, month: 5, day: 8} = result

      # Also handles fractional days (time component truncated)
      result = TransformerUtils.parse_datetime_auto("45420.5")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "does not parse regular numeric strings as serial numbers" do
      # Strings that look like they could be serial numbers but are within
      # typical date ranges should still be tried as dates first
      # "20240508" should NOT be parsed as serial number 20,240,508
      result = TransformerUtils.parse_datetime_auto("20240508")
      # This is ambiguous - could be YYYYMMDD or serial, but should fail gracefully
      # For now it returns nil since it's not a valid date format
      assert is_nil(result)
    end
  end

  describe "fetch_value/3 column name normalization" do
    test "handles exact column name match" do
      row = %{"Amount" => "100.00"}
      mapping = %{"total_amount" => "Amount"}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end

    test "handles case-insensitive column name match" do
      row = %{"amount" => "100.00"}
      mapping = %{"total_amount" => "Amount"}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end

    test "handles whitespace in column names" do
      row = %{"Amount " => "100.00"}
      mapping = %{"total_amount" => "Amount"}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end

    test "handles both case and whitespace differences" do
      row = %{" AMOUNT " => "100.00"}
      mapping = %{"total_amount" => "amount"}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end

    test "trims whitespace from mapping column names" do
      row = %{"Amount" => "100.00"}
      mapping = %{"total_amount" => " Amount "}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end

    test "returns nil for blank strings" do
      row = %{"Amount" => "  "}
      mapping = %{"total_amount" => "Amount"}

      assert is_nil(TransformerUtils.fetch_value(row, mapping, "total_amount"))
    end

    test "returns nil for empty strings" do
      row = %{"Amount" => ""}
      mapping = %{"total_amount" => "Amount"}

      assert is_nil(TransformerUtils.fetch_value(row, mapping, "total_amount"))
    end

    test "falls back to field name when not in mapping" do
      row = %{"total_amount" => "100.00"}
      mapping = %{}

      assert TransformerUtils.fetch_value(row, mapping, "total_amount") == "100.00"
    end
  end

  describe "fetch_datetime/4 with auto format" do
    test "uses auto-detection by default" do
      row = %{"date" => "05/08/2024"}
      mapping = %{"date" => "date"}
      options = %{}

      result = TransformerUtils.fetch_datetime(row, mapping, options, "date")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "respects explicit date_format when provided" do
      row = %{"date" => "08/05/2024"}
      mapping = %{"date" => "date"}
      options = %{"date_format" => "dmy"}

      result = TransformerUtils.fetch_datetime(row, mapping, options, "date")
      # DMY: 08/05/2024 = May 8, 2024
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "returns nil when field is missing" do
      row = %{}
      mapping = %{"date" => "date"}
      options = %{}

      assert is_nil(TransformerUtils.fetch_datetime(row, mapping, options, "date"))
    end
  end

  # ===========================================================================
  # fetch_with_default/4
  # ===========================================================================

  describe "fetch_with_default/4" do
    test "returns value when present" do
      row = %{"currency" => "EUR"}
      mapping = %{"currency" => "currency"}

      assert TransformerUtils.fetch_with_default(row, mapping, "currency", "USD") == "EUR"
    end

    test "returns default when value is nil" do
      row = %{"currency" => nil}
      mapping = %{"currency" => "currency"}

      assert TransformerUtils.fetch_with_default(row, mapping, "currency", "USD") == "USD"
    end

    test "returns default when value is empty string" do
      row = %{"currency" => ""}
      mapping = %{"currency" => "currency"}

      assert TransformerUtils.fetch_with_default(row, mapping, "currency", "USD") == "USD"
    end

    test "returns default when field is not in row" do
      row = %{}
      mapping = %{"currency" => "currency"}

      assert TransformerUtils.fetch_with_default(row, mapping, "currency", "USD") == "USD"
    end
  end

  # ===========================================================================
  # parse_datetime/2 with explicit format
  # ===========================================================================

  describe "parse_datetime/2" do
    test "parses ISO8601 datetime with any format flag" do
      result = TransformerUtils.parse_datetime("2024-05-08T12:00:00Z", "mdy")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses MDY format" do
      result = TransformerUtils.parse_datetime("05/08/2024", "mdy")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses DMY format" do
      result = TransformerUtils.parse_datetime("08/05/2024", "dmy")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses YMD format" do
      result = TransformerUtils.parse_datetime("2024/05/08", "ymd")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "parses ISO8601 format" do
      result = TransformerUtils.parse_datetime("2024-05-08", "iso8601")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "handles two-digit year in MDY format" do
      result = TransformerUtils.parse_datetime("05/08/24", "mdy")
      assert %DateTime{year: 2024, month: 5, day: 8} = result
    end

    test "returns nil for non-binary input" do
      assert is_nil(TransformerUtils.parse_datetime(nil, "mdy"))
      assert is_nil(TransformerUtils.parse_datetime(42, "mdy"))
    end

    test "returns nil for invalid date string" do
      assert is_nil(TransformerUtils.parse_datetime("not-a-date", "mdy"))
    end
  end

  # ===========================================================================
  # normalize_decimal/2
  # ===========================================================================

  describe "normalize_decimal/2" do
    test "returns nil for nil input" do
      assert is_nil(TransformerUtils.normalize_decimal(nil, %{}))
    end

    test "removes thousand separators (commas) with dot decimal" do
      assert TransformerUtils.normalize_decimal("1,234.56", %{}) == "1234.56"
    end

    test "handles European comma decimal separator" do
      options = %{"decimal_separator" => "comma"}
      assert TransformerUtils.normalize_decimal("1.234,56", options) == "1234.56"
    end

    test "returns simple values unchanged with dot separator" do
      assert TransformerUtils.normalize_decimal("100.50", %{}) == "100.50"
    end

    test "handles value without separators" do
      assert TransformerUtils.normalize_decimal("100", %{}) == "100"
    end

    test "passes through non-string values" do
      assert TransformerUtils.normalize_decimal(42, %{}) == 42
    end

    test "defaults to dot separator when not specified" do
      assert TransformerUtils.normalize_decimal("1,000", %{}) == "1000"
    end
  end

  # ===========================================================================
  # parse_decimal/1
  # ===========================================================================

  describe "parse_decimal/1" do
    test "parses valid decimal string" do
      result = TransformerUtils.parse_decimal("123.45")
      assert Decimal.equal?(result, Decimal.new("123.45"))
    end

    test "returns zero for nil" do
      assert Decimal.equal?(TransformerUtils.parse_decimal(nil), Decimal.new("0"))
    end

    test "returns zero for invalid string" do
      assert Decimal.equal?(TransformerUtils.parse_decimal("not_a_number"), Decimal.new("0"))
    end

    test "returns zero for non-binary input" do
      assert Decimal.equal?(TransformerUtils.parse_decimal(:atom), Decimal.new("0"))
    end

    test "handles string with trailing text" do
      result = TransformerUtils.parse_decimal("100.00 USD")
      assert Decimal.equal?(result, Decimal.new("100.00"))
    end

    test "parses negative decimals" do
      result = TransformerUtils.parse_decimal("-50.25")
      assert Decimal.equal?(result, Decimal.new("-50.25"))
    end
  end

  # ===========================================================================
  # blank_to_nil/1
  # ===========================================================================

  describe "blank_to_nil/1" do
    test "returns nil for nil" do
      assert is_nil(TransformerUtils.blank_to_nil(nil))
    end

    test "returns nil for empty string" do
      assert is_nil(TransformerUtils.blank_to_nil(""))
    end

    test "returns nil for whitespace-only string" do
      assert is_nil(TransformerUtils.blank_to_nil("   "))
    end

    test "trims and returns non-blank strings" do
      assert TransformerUtils.blank_to_nil("  hello  ") == "hello"
    end

    test "returns non-binary values unchanged" do
      assert TransformerUtils.blank_to_nil(42) == 42
      assert TransformerUtils.blank_to_nil(:atom) == :atom
    end
  end

  # ===========================================================================
  # to_int/1
  # ===========================================================================

  describe "to_int/1" do
    test "parses valid integer string" do
      assert TransformerUtils.to_int("42") == 42
    end

    test "parses negative integer string" do
      assert TransformerUtils.to_int("-10") == -10
    end

    test "returns 0 for non-numeric string" do
      assert TransformerUtils.to_int("abc") == 0
    end

    test "parses leading digits from mixed string" do
      assert TransformerUtils.to_int("42abc") == 42
    end

    test "returns 0 for empty string" do
      assert TransformerUtils.to_int("") == 0
    end
  end

  # ===========================================================================
  # compact_payload/1
  # ===========================================================================

  describe "compact_payload/1" do
    test "removes nil values" do
      payload = %{"a" => "hello", "b" => nil, "c" => "world"}

      assert TransformerUtils.compact_payload(payload) == %{"a" => "hello", "c" => "world"}
    end

    test "removes empty map values" do
      payload = %{"a" => "hello", "b" => %{}, "c" => "world"}

      assert TransformerUtils.compact_payload(payload) == %{"a" => "hello", "c" => "world"}
    end

    test "keeps non-nil, non-empty-map values" do
      payload = %{"a" => "hello", "b" => 0, "c" => false, "d" => []}

      result = TransformerUtils.compact_payload(payload)

      assert result["a"] == "hello"
      assert result["b"] == 0
      assert result["c"] == false
      assert result["d"] == []
    end

    test "returns empty map when all values are nil" do
      assert TransformerUtils.compact_payload(%{"a" => nil, "b" => nil}) == %{}
    end
  end

  # ===========================================================================
  # first_present/2
  # ===========================================================================

  describe "first_present/2" do
    test "returns first non-nil value" do
      rows = [%{"a" => nil}, %{"a" => "hello"}, %{"a" => "world"}]

      result = TransformerUtils.first_present(rows, &Map.get(&1, "a"))

      assert result == "hello"
    end

    test "returns nil when all values are nil" do
      rows = [%{"a" => nil}, %{"a" => nil}]

      assert is_nil(TransformerUtils.first_present(rows, &Map.get(&1, "a")))
    end

    test "returns first value when all are present" do
      rows = [%{"a" => "first"}, %{"a" => "second"}]

      result = TransformerUtils.first_present(rows, &Map.get(&1, "a"))

      assert result == "first"
    end

    test "returns nil for empty list" do
      assert is_nil(TransformerUtils.first_present([], &Map.get(&1, "a")))
    end
  end
end
