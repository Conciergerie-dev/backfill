# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.TypesTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Field
  alias Backfill.Contracts.Types

  describe "parse/3 with :string" do
    test "trims whitespace" do
      assert {:ok, "hello"} = Types.parse("  hello  ", :string)
    end

    test "converts blank to nil" do
      assert {:ok, nil} = Types.parse("", :string)
      assert {:ok, nil} = Types.parse("   ", :string)
    end

    test "passes nil through" do
      assert {:ok, nil} = Types.parse(nil, :string)
    end
  end

  describe "parse/3 with :uuid" do
    test "accepts canonical UUID strings" do
      uuid = Ecto.UUID.generate()
      assert {:ok, ^uuid} = Types.parse(uuid, :uuid)
    end

    test "normalizes uppercase UUID strings" do
      uuid = Ecto.UUID.generate()
      uppercase_uuid = String.upcase(uuid)
      assert {:ok, ^uuid} = Types.parse(uppercase_uuid, :uuid)
    end

    test "rejects account codes and names" do
      assert {:error, "invalid uuid: 6100"} = Types.parse("6100", :uuid)
      assert {:error, "invalid uuid: Accounts Payable"} = Types.parse("Accounts Payable", :uuid)
    end
  end

  describe "parse_decimal/1" do
    test "parses string decimal" do
      assert {:ok, %Decimal{}} = Types.parse_decimal("123.45")
      {:ok, d} = Types.parse_decimal("123.45")
      assert Decimal.equal?(d, Decimal.new("123.45"))
    end

    test "strips currency symbols" do
      {:ok, d} = Types.parse_decimal("$1,234.56")
      assert Decimal.equal?(d, Decimal.new("1234.56"))
    end

    test "handles parentheses as negative" do
      {:ok, d} = Types.parse_decimal("(500.00)")
      assert Decimal.equal?(d, Decimal.new("-500.00"))
    end

    test "passes through Decimal structs" do
      d = Decimal.new("42")
      assert {:ok, ^d} = Types.parse_decimal(d)
    end

    test "handles integers" do
      {:ok, d} = Types.parse_decimal(42)
      assert Decimal.equal?(d, Decimal.new(42))
    end

    test "returns nil for blank string" do
      assert {:ok, nil} = Types.parse_decimal("")
    end

    test "returns error for invalid" do
      assert {:error, _} = Types.parse_decimal("not a number")
    end
  end

  describe "parse_datetime/1" do
    test "parses ISO 8601 datetime" do
      assert {:ok, %DateTime{}} = Types.parse_datetime("2026-03-07T12:00:00Z")
    end

    test "parses ISO 8601 date as start of day" do
      {:ok, dt} = Types.parse_datetime("2026-03-07")
      assert dt.year == 2026
      assert dt.month == 3
      assert dt.day == 7
      assert dt.hour == 0
    end

    test "passes through DateTime structs" do
      dt = DateTime.utc_now()
      assert {:ok, ^dt} = Types.parse_datetime(dt)
    end

    test "converts NaiveDateTime to UTC" do
      naive = ~N[2026-03-07 12:00:00]
      {:ok, dt} = Types.parse_datetime(naive)
      assert dt.time_zone == "Etc/UTC"
    end

    test "returns nil for blank" do
      assert {:ok, nil} = Types.parse_datetime("")
    end
  end

  describe "parse_date/1" do
    test "parses ISO date" do
      assert {:ok, ~D[2026-03-07]} = Types.parse_date("2026-03-07")
    end

    test "passes through Date structs" do
      assert {:ok, ~D[2026-01-01]} = Types.parse_date(~D[2026-01-01])
    end

    test "extracts date from DateTime" do
      dt = DateTime.utc_now()
      {:ok, date} = Types.parse_date(dt)
      assert date == DateTime.to_date(dt)
    end
  end

  describe "parse_boolean/1" do
    test "parses string booleans" do
      assert {:ok, true} = Types.parse_boolean("true")
      assert {:ok, true} = Types.parse_boolean("1")
      assert {:ok, true} = Types.parse_boolean("yes")
      assert {:ok, false} = Types.parse_boolean("false")
      assert {:ok, false} = Types.parse_boolean("0")
      assert {:ok, false} = Types.parse_boolean("no")
    end

    test "passes through booleans" do
      assert {:ok, true} = Types.parse_boolean(true)
      assert {:ok, false} = Types.parse_boolean(false)
    end

    test "is case insensitive" do
      assert {:ok, true} = Types.parse_boolean("TRUE")
      assert {:ok, true} = Types.parse_boolean("Yes")
    end
  end

  describe "parse_map/1" do
    test "parses JSON string" do
      assert {:ok, %{"key" => "val"}} = Types.parse_map(~s({"key": "val"}))
    end

    test "passes through maps" do
      assert {:ok, %{"a" => 1}} = Types.parse_map(%{"a" => 1})
    end

    test "returns nil for blank" do
      assert {:ok, nil} = Types.parse_map("")
    end

    test "returns error for non-object JSON" do
      assert {:error, _} = Types.parse_map("[1,2,3]")
    end
  end

  describe "parse/3 with object types" do
    test "treats nested object contracts as opaque maps" do
      object_type = {:object, [%Field{name: :amount, type: :decimal, required: true}]}

      assert {:ok, %{"amount" => "12.34"}} =
               Types.parse(~s({"amount": "12.34"}), object_type)
    end
  end

  describe "parse_array/1" do
    test "parses JSON array string" do
      assert {:ok, [1, 2, 3]} = Types.parse_array("[1,2,3]")
    end

    test "passes through lists" do
      assert {:ok, [1, 2]} = Types.parse_array([1, 2])
    end
  end

  describe "parse_integer/1" do
    test "parses string integer" do
      assert {:ok, 42} = Types.parse_integer("42")
    end

    test "passes through integers" do
      assert {:ok, 42} = Types.parse_integer(42)
    end

    test "truncates floats" do
      assert {:ok, 42} = Types.parse_integer(42.9)
    end
  end

  describe "serialize/1" do
    test "serializes Decimal" do
      assert "123.45" = Types.serialize(Decimal.new("123.45"))
    end

    test "serializes DateTime" do
      dt = ~U[2026-03-07 12:00:00Z]
      assert "2026-03-07T12:00:00Z" = Types.serialize(dt)
    end

    test "serializes Date" do
      assert "2026-03-07" = Types.serialize(~D[2026-03-07])
    end

    test "serializes map as JSON" do
      assert ~s({"key":"val"}) = Types.serialize(%{"key" => "val"})
    end

    test "serializes boolean" do
      assert "true" = Types.serialize(true)
      assert "false" = Types.serialize(false)
    end

    test "returns nil for nil" do
      assert nil == Types.serialize(nil)
    end
  end
end
