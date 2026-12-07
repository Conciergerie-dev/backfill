# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.DimensionValidatorTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.DimensionValidator

  describe "parse_mode_header/1" do
    test "returns :strict for strict header" do
      assert DimensionValidator.parse_mode_header("strict") == :strict
    end

    test "returns :permissive for permissive header" do
      assert DimensionValidator.parse_mode_header("permissive") == :permissive
    end

    test "returns :warn for nil header" do
      assert DimensionValidator.parse_mode_header(nil) == :warn
    end

    test "returns :warn for unknown header value" do
      assert DimensionValidator.parse_mode_header("invalid") == :warn
    end

    test "returns :warn for empty string" do
      assert DimensionValidator.parse_mode_header("") == :warn
    end
  end

  describe "format_api_errors/1" do
    test "formats unknown_key errors" do
      errors = [{:unknown_key, "location"}]
      result = DimensionValidator.format_api_errors(errors)

      assert result.error == "dimension_validation_failed"
      assert result.message == "One or more dimension values are invalid"
      assert length(result.details) == 1

      [detail] = result.details
      assert detail.type == "unknown_key"
      assert detail.key == "location"
      assert detail.message =~ "location"
    end

    test "formats invalid_value errors" do
      errors = [{:invalid_value, "region", "must be a valid region code"}]
      result = DimensionValidator.format_api_errors(errors)

      [detail] = result.details
      assert detail.type == "invalid_value"
      assert detail.key == "region"
      assert detail.message == "must be a valid region code"
    end

    test "formats missing_required errors" do
      errors = [{:missing_required, "cost_center"}]
      result = DimensionValidator.format_api_errors(errors)

      [detail] = result.details
      assert detail.type == "missing_required"
      assert detail.key == "cost_center"
      assert detail.message =~ "cost_center"
    end

    test "formats type_mismatch errors" do
      errors = [{:type_mismatch, "amount", "number", "abc"}]
      result = DimensionValidator.format_api_errors(errors)

      [detail] = result.details
      assert detail.type == "type_mismatch"
      assert detail.key == "amount"
      assert detail.message =~ "number"
    end

    test "formats multiple errors" do
      errors = [
        {:unknown_key, "foo"},
        {:missing_required, "bar"},
        {:invalid_value, "baz", "bad value"}
      ]

      result = DimensionValidator.format_api_errors(errors)
      assert length(result.details) == 3
    end

    test "handles unknown error tuples gracefully" do
      errors = [{:some_other_error, "context"}]
      result = DimensionValidator.format_api_errors(errors)

      [detail] = result.details
      assert detail.type == "unknown"
    end
  end

  describe "validate_payload/3" do
    test "permissive mode always returns :ok" do
      assert :ok ==
               DimensionValidator.validate_payload(
                 Ecto.UUID.generate(),
                 %{"dimensions" => %{"unknown" => "value"}},
                 mode: :permissive
               )
    end

    test "returns :ok when no dimensions present" do
      assert :ok ==
               DimensionValidator.validate_payload(
                 Ecto.UUID.generate(),
                 %{"invoice_id" => "inv_1"},
                 mode: :strict
               )
    end

    test "returns :ok for empty dimensions map" do
      assert :ok ==
               DimensionValidator.validate_payload(
                 Ecto.UUID.generate(),
                 %{"dimensions" => %{}},
                 mode: :strict
               )
    end

    test "extracts dimensions from atom keys" do
      # With no dimensions (atom key), should pass
      assert :ok ==
               DimensionValidator.validate_payload(
                 Ecto.UUID.generate(),
                 %{dimensions: %{}},
                 mode: :strict
               )
    end
  end
end
