# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.LineValidationTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Backfill.Connectors.Shared.LineValidation

  describe "validate_lines!/2" do
    test "passes valid lines through unchanged" do
      lines = [
        %{
          "line_type" => "line_item",
          "line_ref" => "item_1",
          "amount" => Decimal.new("100.00")
        },
        %{
          "line_type" => "tax",
          "line_ref" => "tax_1",
          "amount" => Decimal.new("8.00"),
          "metadata" => %{"tax_behavior" => "exclusive"}
        }
      ]

      result = LineValidation.validate_lines!(lines)
      assert result == lines
    end

    test "logs warning for invalid line_type" do
      lines = [
        %{
          "line_type" => "invalid_type",
          "line_ref" => "item_1",
          "amount" => Decimal.new("100.00")
        }
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_lines!(lines)
        end)

      assert log =~ "Invalid line_type"
    end

    test "logs warning for negative amount" do
      lines = [
        %{
          "line_type" => "line_item",
          "line_ref" => "item_1",
          "amount" => Decimal.new("-100.00")
        }
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_lines!(lines)
        end)

      assert log =~ "negative"
    end

    test "logs warning for non-Decimal amount" do
      lines = [
        %{
          "line_type" => "line_item",
          "line_ref" => "item_1",
          "amount" => 100.00
        }
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_lines!(lines)
        end)

      assert log =~ "not a Decimal"
    end
  end

  describe "validate_required_metadata!/1" do
    test "passes tax line with tax_behavior" do
      line = %{
        "line_type" => "tax",
        "line_ref" => "tax_1",
        "amount" => Decimal.new("8.00"),
        "metadata" => %{"tax_behavior" => "exclusive"}
      }

      result = LineValidation.validate_required_metadata!(line)
      assert result == line
    end

    test "logs warning for tax line missing tax_behavior" do
      line = %{
        "line_type" => "tax",
        "line_ref" => "tax_1",
        "amount" => Decimal.new("8.00"),
        "metadata" => %{}
      }

      log =
        capture_log(fn ->
          LineValidation.validate_required_metadata!(line)
        end)

      assert log =~ "tax_behavior"
    end

    test "logs warning for tax line missing metadata entirely" do
      line = %{
        "line_type" => "tax",
        "line_ref" => "tax_1",
        "amount" => Decimal.new("8.00")
      }

      log =
        capture_log(fn ->
          LineValidation.validate_required_metadata!(line)
        end)

      assert log =~ "missing metadata"
    end

    test "passes non-tax lines without special validation" do
      line = %{
        "line_type" => "line_item",
        "line_ref" => "item_1",
        "amount" => Decimal.new("100.00")
      }

      log =
        capture_log(fn ->
          LineValidation.validate_required_metadata!(line)
        end)

      refute log =~ "[LineValidation]"
    end
  end

  describe "validate_unique_refs!/1" do
    test "passes lines with unique refs" do
      lines = [
        %{"line_ref" => "item_1"},
        %{"line_ref" => "item_2"},
        %{"line_ref" => "tax_1"}
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_unique_refs!(lines)
        end)

      refute log =~ "Duplicate line_refs"
    end

    test "logs warning for duplicate refs" do
      lines = [
        %{"line_ref" => "item_1"},
        %{"line_ref" => "item_1"},
        %{"line_ref" => "tax_1"}
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_unique_refs!(lines)
        end)

      assert log =~ "Duplicate line_refs"
    end

    test "ignores nil refs" do
      lines = [
        %{"line_ref" => nil},
        %{"line_ref" => nil},
        %{"line_ref" => "item_1"}
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_unique_refs!(lines)
        end)

      refute log =~ "Duplicate line_refs"
    end
  end

  describe "validate_totals!/2" do
    test "passes when totals match" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")}
      ]

      log =
        capture_log(fn ->
          LineValidation.validate_totals!(lines, Decimal.new("108.00"))
        end)

      refute log =~ "Line total mismatch"
    end

    test "passes within rounding tolerance" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")}
      ]

      log =
        capture_log(fn ->
          # 108.01 is within 0.02 tolerance
          LineValidation.validate_totals!(lines, Decimal.new("108.01"))
        end)

      refute log =~ "Line total mismatch"
    end

    test "logs warning when totals mismatch beyond tolerance" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")}
      ]

      log =
        capture_log(fn ->
          # 110.00 is not within 0.02 tolerance
          LineValidation.validate_totals!(lines, Decimal.new("110.00"))
        end)

      assert log =~ "Line total mismatch"
    end

    test "accounts for discounts in total" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")},
        %{"line_type" => "discount", "amount" => Decimal.new("10.00")}
      ]

      log =
        capture_log(fn ->
          # 100 + 8 - 10 = 98
          LineValidation.validate_totals!(lines, Decimal.new("98.00"))
        end)

      refute log =~ "Line total mismatch"
    end

    test "accounts for shipping and service fee lines in total" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")},
        %{"line_type" => "shipping", "amount" => Decimal.new("5.00")},
        %{
          "line_type" => "service",
          "amount" => Decimal.new("2.00"),
          "metadata" => %{"component_type" => "handling", "source_line_type" => "handling"}
        },
        %{
          "line_type" => "service",
          "amount" => Decimal.new("3.00"),
          "metadata" => %{"component_type" => "fee", "source_line_type" => "fee"}
        },
        %{"line_type" => "discount", "amount" => Decimal.new("10.00")}
      ]

      log =
        capture_log(fn ->
          # 100 + 8 + 5 + 2 + 3 - 10 = 108
          LineValidation.validate_totals!(lines, Decimal.new("108.00"))
        end)

      refute log =~ "Line total mismatch"
    end
  end

  describe "compute_total_from_lines/1" do
    test "computes total from all line types" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")},
        %{"line_type" => "shipping", "amount" => Decimal.new("5.00")},
        %{"line_type" => "discount", "amount" => Decimal.new("10.00")}
      ]

      result = LineValidation.compute_total_from_lines(lines)

      # 100 + 8 + 5 - 10 = 103
      assert result == Decimal.new("103.00")
    end

    test "handles empty list" do
      result = LineValidation.compute_total_from_lines([])
      assert result == Decimal.new(0)
    end
  end
end
