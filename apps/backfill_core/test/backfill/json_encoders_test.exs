# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.JsonEncodersTest do
  use ExUnit.Case, async: true

  alias Backfill.JsonEncoders

  describe "to_json_safe/1 — scalars" do
    test "passes through strings" do
      assert JsonEncoders.to_json_safe("hello") == "hello"
    end

    test "passes through integers" do
      assert JsonEncoders.to_json_safe(42) == 42
    end

    test "passes through floats" do
      assert JsonEncoders.to_json_safe(3.14) == 3.14
    end

    test "passes through booleans" do
      assert JsonEncoders.to_json_safe(true) == true
      assert JsonEncoders.to_json_safe(false) == false
    end

    test "passes through nil" do
      assert JsonEncoders.to_json_safe(nil) == nil
    end

    test "passes through atoms" do
      assert JsonEncoders.to_json_safe(:ok) == :ok
    end
  end

  describe "to_json_safe/1 — date/time types" do
    test "converts DateTime to ISO8601 string" do
      dt = ~U[2025-01-22 10:30:00Z]
      assert JsonEncoders.to_json_safe(dt) == "2025-01-22T10:30:00Z"
    end

    test "converts NaiveDateTime to ISO8601 string" do
      ndt = ~N[2025-01-22 10:30:00]
      assert JsonEncoders.to_json_safe(ndt) == "2025-01-22T10:30:00"
    end

    test "converts Date to ISO8601 string" do
      assert JsonEncoders.to_json_safe(~D[2025-01-22]) == "2025-01-22"
    end

    test "converts Time to ISO8601 string" do
      assert JsonEncoders.to_json_safe(~T[10:30:00]) == "10:30:00"
    end
  end

  describe "to_json_safe/1 — Decimal" do
    test "converts Decimal to string" do
      assert JsonEncoders.to_json_safe(Decimal.new("10.00")) == "10.00"
    end

    test "preserves Decimal precision" do
      assert JsonEncoders.to_json_safe(Decimal.new("0.123456")) == "0.123456"
    end
  end

  describe "to_json_safe/1 — Ash.NotLoaded" do
    test "converts Ash.NotLoaded to nil" do
      assert JsonEncoders.to_json_safe(%Ash.NotLoaded{type: :relationship}) == nil
    end
  end

  describe "to_json_safe/1 — tuples" do
    test "converts tuple to list" do
      assert JsonEncoders.to_json_safe({1, 2, 3}) == [1, 2, 3]
    end

    test "recursively converts tuple contents" do
      assert JsonEncoders.to_json_safe({~D[2025-01-01], Decimal.new("5")}) == [
               "2025-01-01",
               "5"
             ]
    end
  end

  describe "to_json_safe/1 — lists" do
    test "recursively converts list elements" do
      input = [~D[2025-01-01], Decimal.new("10"), "hello"]
      assert JsonEncoders.to_json_safe(input) == ["2025-01-01", "10", "hello"]
    end

    test "handles empty list" do
      assert JsonEncoders.to_json_safe([]) == []
    end
  end

  describe "to_json_safe/1 — maps" do
    test "recursively converts map values" do
      input = %{date: ~D[2025-01-22], amount: Decimal.new("10.00")}
      result = JsonEncoders.to_json_safe(input)

      assert result == %{date: "2025-01-22", amount: "10.00"}
    end

    test "handles nested maps" do
      input = %{outer: %{inner: ~D[2025-01-22]}}
      result = JsonEncoders.to_json_safe(input)

      assert result == %{outer: %{inner: "2025-01-22"}}
    end

    test "handles empty map" do
      assert JsonEncoders.to_json_safe(%{}) == %{}
    end
  end

  describe "to_json_safe/1 — structs" do
    test "converts struct to map and drops __meta__ by default" do
      struct = %URI{host: "example.com", port: 443, scheme: "https"}
      result = JsonEncoders.to_json_safe(struct)

      assert is_map(result)
      refute Map.has_key?(result, :__struct__)
      assert result[:host] == "example.com"
    end

    test "drops custom keys with :drop option" do
      struct = %URI{host: "example.com", port: 443, scheme: "https"}
      result = JsonEncoders.to_json_safe(struct, drop: [:__meta__, :port])

      refute Map.has_key?(result, :port)
      assert result[:host] == "example.com"
    end
  end

  describe "Jason.Encoder implementations" do
    test "encodes Splode.Stacktrace as string" do
      stacktrace = %Splode.Stacktrace{stacktrace: []}
      assert Jason.encode!(stacktrace) == "\"[stacktrace]\""
    end

    test "encodes Ash.Error.Changes.InvalidAttribute as map" do
      error = %Ash.Error.Changes.InvalidAttribute{
        field: :email,
        message: "is invalid",
        value: "bad"
      }

      result = Jason.decode!(Jason.encode!(error))
      assert result["type"] == "invalid_attribute"
      assert result["field"] == "email"
      assert result["message"] == "is invalid"
    end

    test "encodes Ash.Error.Invalid as map" do
      error = %Ash.Error.Invalid{errors: []}
      result = Jason.decode!(Jason.encode!(error))
      assert result["type"] == "invalid"
      assert result["errors"] == []
    end

    test "encodes Ash.Error.Unknown as map" do
      error = %Ash.Error.Unknown{errors: []}
      result = Jason.decode!(Jason.encode!(error))
      assert result["type"] == "unknown"
      assert result["errors"] == []
    end

    test "encodes Ash.Error.Unknown.UnknownError as map" do
      error = %Ash.Error.Unknown.UnknownError{error: "something broke"}
      result = Jason.decode!(Jason.encode!(error))
      assert result["type"] == "unknown_error"
      assert is_binary(result["error"])
    end
  end
end
