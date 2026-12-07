# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.ErrorTest do
  use ExUnit.Case, async: true

  alias Backfill.Policies.Error
  alias Backfill.Policies.Error.{ValidationError, BalanceError, ConfigError, TransformationError}

  # ==========================================================================
  # Exception Creation
  # ==========================================================================

  describe "ValidationError" do
    test "creates exception with message and context" do
      error = ValidationError.exception(message: "missing field", context: %{field: :amount})
      assert error.message == "missing field"
      assert error.context == %{field: :amount}
    end

    test "defaults context to empty map" do
      error = ValidationError.exception(message: "bad data")
      assert error.context == %{}
    end

    test "is an exception" do
      error = ValidationError.exception(message: "test")
      assert is_exception(error)
    end
  end

  describe "BalanceError" do
    test "creates exception with message and context" do
      error = BalanceError.exception(message: "debits != credits", context: %{diff: "10.00"})
      assert error.message == "debits != credits"
      assert error.context == %{diff: "10.00"}
    end
  end

  describe "ConfigError" do
    test "creates exception with message and context" do
      error = ConfigError.exception(message: "missing account", context: %{account: "1000"})
      assert error.message == "missing account"
      assert error.context == %{account: "1000"}
    end
  end

  describe "TransformationError" do
    test "creates exception with message and context" do
      error = TransformationError.exception(message: "failed", context: %{step: "map"})
      assert error.message == "failed"
      assert error.context == %{step: "map"}
    end
  end

  # ==========================================================================
  # to_error_map/1
  # ==========================================================================

  describe "to_error_map/1 — ValidationError" do
    test "returns validation_failed category" do
      error = ValidationError.exception(message: "missing field", context: %{field: :amount})
      result = Error.to_error_map(error)

      assert result.category == "validation_failed"
      assert result.message == "missing field"
      assert result.context == %{"field" => "amount"}
      assert result.stacktrace == []
    end
  end

  describe "to_error_map/1 — BalanceError" do
    test "returns balance_mismatch category" do
      error = BalanceError.exception(message: "unbalanced")
      result = Error.to_error_map(error)

      assert result.category == "balance_mismatch"
      assert result.message == "unbalanced"
    end
  end

  describe "to_error_map/1 — ConfigError" do
    test "returns config_missing category" do
      error = ConfigError.exception(message: "no config")
      result = Error.to_error_map(error)

      assert result.category == "config_missing"
      assert result.message == "no config"
    end
  end

  describe "to_error_map/1 — TransformationError" do
    test "returns transformation_error category" do
      error = TransformationError.exception(message: "rule failed")
      result = Error.to_error_map(error)

      assert result.category == "transformation_error"
      assert result.message == "rule failed"
    end
  end

  describe "to_error_map/1 — Ash errors (struct with errors list)" do
    test "extracts error messages from errors list" do
      # Simulates an Ash error struct with an errors list
      error = %Ash.Error.Invalid{
        errors: [
          %{message: "is required"},
          %{message: "must be positive"}
        ]
      }

      result = Error.to_error_map(error)

      assert result.category == "ash_error"
      assert result.message =~ "is required"
      assert result.message =~ "must be positive"
      assert result.context["error_count"] == 2
    end
  end

  describe "to_error_map/1 — generic exception" do
    test "returns exception category" do
      error = RuntimeError.exception("something broke")
      result = Error.to_error_map(error)

      assert result.category == "exception"
      assert result.message == "something broke"
      assert result.context["exception_type"] =~ "RuntimeError"
    end
  end

  describe "to_error_map/1 — unknown value" do
    test "returns unknown_error category for non-exception" do
      result = Error.to_error_map("just a string")

      assert result.category == "unknown_error"
      assert is_binary(result.message)
      assert result.context == %{}
    end

    test "handles atom" do
      result = Error.to_error_map(:some_error)

      assert result.category == "unknown_error"
      assert result.message =~ "some_error"
    end
  end

  # ==========================================================================
  # Context sanitization
  # ==========================================================================

  describe "to_error_map/1 — context sanitization" do
    test "converts atom keys to strings" do
      error = ValidationError.exception(message: "test", context: %{key: "value"})
      result = Error.to_error_map(error)

      assert result.context == %{"key" => "value"}
    end

    test "converts atom values to strings" do
      error = ValidationError.exception(message: "test", context: %{status: :active})
      result = Error.to_error_map(error)

      assert result.context == %{"status" => "active"}
    end

    test "preserves numeric values" do
      error = ValidationError.exception(message: "test", context: %{count: 5})
      result = Error.to_error_map(error)

      assert result.context["count"] == 5
    end

    test "preserves boolean values" do
      error = ValidationError.exception(message: "test", context: %{valid: true})
      result = Error.to_error_map(error)

      assert result.context["valid"] == true
    end

    test "sanitizes nested maps" do
      error = ValidationError.exception(message: "test", context: %{nested: %{a: :b}})
      result = Error.to_error_map(error)

      assert result.context["nested"] == %{"a" => "b"}
    end

    test "inspects unsupported types" do
      error = ValidationError.exception(message: "test", context: %{pid: self()})
      result = Error.to_error_map(error)

      assert is_binary(result.context["pid"])
      assert result.context["pid"] =~ "#PID"
    end

    test "handles non-map context" do
      error = ValidationError.exception(message: "test", context: "not a map")
      result = Error.to_error_map(error)

      assert result.context == %{}
    end
  end
end
