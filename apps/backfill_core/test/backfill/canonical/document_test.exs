# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.DocumentTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Document

  defmodule TestStruct do
    defstruct [:name, :value, :amount, :date, :timestamp, :present, :absent, :items]
  end

  describe "parse_decimal/1" do
    test "passes through Decimal values (normalized)" do
      result = Document.parse_decimal(Decimal.new("10.50"))
      assert Decimal.equal?(result, Decimal.new("10.5"))
    end

    test "converts integers" do
      result = Document.parse_decimal(42)
      assert Decimal.equal?(result, Decimal.new(42))
    end

    test "converts floats" do
      result = Document.parse_decimal(3.14)
      assert Decimal.equal?(result, Decimal.new("3.14"))
    end

    test "converts strings" do
      result = Document.parse_decimal("99.99")
      assert Decimal.equal?(result, Decimal.new("99.99"))
    end

    test "converts negative strings" do
      result = Document.parse_decimal("-1000.00")
      assert Decimal.equal?(result, Decimal.new("-1000.00"))
    end

    test "defaults to zero for nil" do
      result = Document.parse_decimal(nil)
      assert Decimal.equal?(result, Decimal.new(0))
    end

    test "defaults to zero for unsupported types" do
      result = Document.parse_decimal(:atom)
      assert Decimal.equal?(result, Decimal.new(0))
    end

    test "handles zero" do
      assert Decimal.equal?(Document.parse_decimal(0), Decimal.new(0))
      assert Decimal.equal?(Document.parse_decimal("0"), Decimal.new(0))
      assert Decimal.equal?(Document.parse_decimal(0.0), Decimal.new("0.0"))
    end
  end

  describe "get_field/3" do
    test "gets field by atom key" do
      data = %{name: "Alice"}
      assert Document.get_field(data, :name) == "Alice"
    end

    test "gets field by string key" do
      data = %{"name" => "Bob"}
      assert Document.get_field(data, :name) == "Bob"
    end

    test "prefers string key over atom key" do
      data = %{"name" => "String", name: "Atom"}
      assert Document.get_field(data, :name) == "String"
    end

    test "returns default when key not found" do
      data = %{other: "value"}
      assert Document.get_field(data, :name, "default") == "default"
    end

    test "returns nil default when not specified" do
      data = %{}
      assert Document.get_field(data, :name) == nil
    end

    test "handles string key lookup" do
      data = %{"address" => "123 Main St"}
      assert Document.get_field(data, "address") == "123 Main St"
    end
  end

  describe "normalize_address/1" do
    test "returns nil for nil input" do
      assert Document.normalize_address(nil) == nil
    end

    test "normalizes address with atom keys" do
      address = %{
        name: "John Doe",
        address_line_1: "123 Main St",
        address_line_2: "Suite 100",
        city: "San Francisco",
        state: "CA",
        postal_code: "94102",
        country: "US"
      }

      result = Document.normalize_address(address)

      assert result.name == "John Doe"
      assert result.address_line_1 == "123 Main St"
      assert result.address_line_2 == "Suite 100"
      assert result.city == "San Francisco"
      assert result.state == "CA"
      assert result.postal_code == "94102"
      assert result.country == "US"
    end

    test "normalizes address with line1/line2 aliases" do
      address = %{line1: "456 Oak Ave", line2: "Apt 2B"}

      result = Document.normalize_address(address)

      assert result.address_line_1 == "456 Oak Ave"
      assert result.address_line_2 == "Apt 2B"
    end

    test "prefers address_line_1 over line1" do
      address = %{address_line_1: "Primary", line1: "Alias"}

      result = Document.normalize_address(address)
      assert result.address_line_1 == "Primary"
    end

    test "handles empty address map" do
      result = Document.normalize_address(%{})

      assert result.name == nil
      assert result.address_line_1 == nil
      assert result.city == nil
    end

    test "includes attention field" do
      address = %{attention: "Accounts Payable"}
      result = Document.normalize_address(address)
      assert result.attention == "Accounts Payable"
    end
  end

  describe "to_serializable_map/1" do
    test "converts struct to string-keyed map" do
      result = Document.to_serializable_map(%TestStruct{name: "test", value: 42})

      assert result["name"] == "test"
      assert result["value"] == 42
    end

    test "converts Decimal values to strings" do
      result = Document.to_serializable_map(%TestStruct{amount: Decimal.new("10.50")})

      assert result["amount"] == "10.50"
    end

    test "converts Date values to ISO8601" do
      result = Document.to_serializable_map(%TestStruct{date: ~D[2026-01-15]})

      assert result["date"] == "2026-01-15"
    end

    test "converts DateTime values to ISO8601" do
      dt = DateTime.new!(~D[2026-01-15], ~T[10:30:00], "Etc/UTC")
      result = Document.to_serializable_map(%TestStruct{timestamp: dt})

      assert result["timestamp"] == "2026-01-15T10:30:00Z"
    end

    test "strips nil values" do
      result = Document.to_serializable_map(%TestStruct{present: "yes", absent: nil})

      assert result["present"] == "yes"
      refute Map.has_key?(result, "absent")
    end

    test "converts nested lists" do
      result = Document.to_serializable_map(%TestStruct{items: [1, 2, 3]})
      assert result["items"] == [1, 2, 3]
    end
  end

  describe "maybe_put/3" do
    test "puts non-blank value" do
      assert Document.maybe_put(%{}, :key, "value") == %{key: "value"}
    end

    test "skips nil value" do
      assert Document.maybe_put(%{a: 1}, :b, nil) == %{a: 1}
    end

    test "skips empty string" do
      assert Document.maybe_put(%{a: 1}, :b, "") == %{a: 1}
    end

    test "skips empty list" do
      assert Document.maybe_put(%{a: 1}, :b, []) == %{a: 1}
    end
  end
end
