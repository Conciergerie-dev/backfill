# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.DocumentTotalsSourceTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Helpers.DocumentTotalsSource

  describe "persisted_calculation/1" do
    test "normalizes a payload with full calculation metadata" do
      payload = %{
        "metadata" => %{
          "calculation" => %{
            "totals" => %{"subtotal" => "100.00", "tax" => "8.25", "total" => "108.25"},
            "accepted_components" => [%{"name" => "tax", "source" => "provider"}],
            "conflicts" => [%{"field" => "discount"}],
            "warnings" => ["rounding"]
          }
        }
      }

      assert %{
               "totals" => %{"subtotal" => "100.00", "tax" => "8.25", "total" => "108.25"},
               "accepted_components" => [%{"name" => "tax", "source" => "provider"}],
               "conflicts" => [%{"field" => "discount"}],
               "warnings" => ["rounding"]
             } = DocumentTotalsSource.persisted_calculation(payload)
    end

    test "defaults missing sub-fields to empty collections" do
      payload = %{"metadata" => %{"calculation" => %{"totals" => %{"total" => "10.00"}}}}

      assert %{
               "totals" => %{"total" => "10.00"},
               "accepted_components" => [],
               "conflicts" => [],
               "warnings" => []
             } = DocumentTotalsSource.persisted_calculation(payload)
    end

    test "returns nil when calculation metadata is absent" do
      assert DocumentTotalsSource.persisted_calculation(%{"metadata" => %{}}) == nil
      assert DocumentTotalsSource.persisted_calculation(%{}) == nil
      assert DocumentTotalsSource.persisted_calculation(nil) == nil
    end
  end

  describe "rollup_totals/1" do
    test "builds totals map from first-class rollup fields" do
      record = %{
        currency: "USD",
        subtotal: Decimal.new("100.00"),
        discount_amount: Decimal.new("5.00"),
        tax_amount: Decimal.new("8.25"),
        total_amount: Decimal.new("103.25")
      }

      assert DocumentTotalsSource.rollup_totals(record) == %{
               "currency" => "USD",
               "subtotal" => "100.00",
               "discount" => "5.00",
               "tax" => "8.25",
               "total" => "103.25"
             }
    end

    test "defaults missing rollup fields to \"0\"" do
      assert DocumentTotalsSource.rollup_totals(%{currency: "USD"}) == %{
               "currency" => "USD",
               "subtotal" => "0",
               "discount" => "0",
               "tax" => "0",
               "total" => "0"
             }
    end

    test "accepts string or numeric rollup values without crashing" do
      record = %{
        currency: "USD",
        subtotal: "100.00",
        discount_amount: 0,
        tax_amount: 8.25,
        total_amount: Decimal.new("108.25")
      }

      assert %{
               "currency" => "USD",
               "subtotal" => "100.00",
               "discount" => "0",
               "tax" => "8.25",
               "total" => "108.25"
             } = DocumentTotalsSource.rollup_totals(record)
    end
  end
end
