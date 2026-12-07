# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.DimensionFilterTest do
  use ExUnit.Case, async: true

  alias Backfill.Ledger.Reports.DimensionFilter

  describe "extract_dimension_params/1" do
    test "extracts dimensions from dimensions map" do
      params = %{"dimensions" => %{"class" => "retail", "location" => "us_west"}}
      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{"class" => "retail", "location" => "us_west"}
    end

    test "extracts dimensions from dimension_ prefixed keys" do
      params = %{
        "dimension_class" => "wholesale",
        "dimension_location" => "us-west",
        "other_param" => "ignored"
      }

      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{"class" => "wholesale", "location" => "us-west"}
    end

    test "merges prefixed and explicit dimensions, with explicit taking precedence" do
      params = %{
        "dimension_class" => "retail",
        "dimensions" => %{"class" => "wholesale", "location" => "us_west"}
      }

      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{"class" => "wholesale", "location" => "us_west"}
    end

    test "filters out nil values" do
      params = %{"dimensions" => %{"class" => "retail", "location" => nil}}
      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{"class" => "retail"}
    end

    test "filters out empty string values" do
      params = %{"dimensions" => %{"class" => "retail", "location" => ""}}
      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{"class" => "retail"}
    end

    test "returns empty map when no dimensions present" do
      params = %{"other_param" => "value"}
      result = DimensionFilter.extract_dimension_params(params)

      assert result == %{}
    end
  end

  describe "common_dimension_keys/0" do
    test "returns list of common dimension keys" do
      keys = DimensionFilter.common_dimension_keys()

      assert "class" in keys
      assert "location" in keys
      assert "project" in keys
      assert "cost_center" in keys
    end
  end
end
