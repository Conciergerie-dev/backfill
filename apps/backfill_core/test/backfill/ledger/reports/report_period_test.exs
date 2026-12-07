# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.ReportPeriodTest do
  use ExUnit.Case, async: true

  alias Backfill.Ledger.Reports.ReportPeriod

  @today ~D[2025-07-15]

  describe "date_range_for/2" do
    test "this_month returns first of month to today" do
      assert ReportPeriod.date_range_for(:this_month, @today) ==
               {~D[2025-07-01], ~D[2025-07-15]}
    end

    test "last_month returns full previous month" do
      assert ReportPeriod.date_range_for(:last_month, @today) ==
               {~D[2025-06-01], ~D[2025-06-30]}
    end

    test "last_month in January wraps to December" do
      assert ReportPeriod.date_range_for(:last_month, ~D[2025-01-10]) ==
               {~D[2024-12-01], ~D[2024-12-31]}
    end

    test "this_quarter returns Q3 start to today" do
      assert ReportPeriod.date_range_for(:this_quarter, @today) ==
               {~D[2025-07-01], ~D[2025-07-15]}
    end

    test "this_quarter in Q1" do
      assert ReportPeriod.date_range_for(:this_quarter, ~D[2025-02-20]) ==
               {~D[2025-01-01], ~D[2025-02-20]}
    end

    test "last_quarter from Q3 returns Q2" do
      assert ReportPeriod.date_range_for(:last_quarter, @today) ==
               {~D[2025-04-01], ~D[2025-06-30]}
    end

    test "last_quarter from Q1 wraps to previous year Q4" do
      assert ReportPeriod.date_range_for(:last_quarter, ~D[2025-02-15]) ==
               {~D[2024-10-01], ~D[2024-12-31]}
    end

    test "year_to_date returns Jan 1 to today" do
      assert ReportPeriod.date_range_for(:year_to_date, @today) ==
               {~D[2025-01-01], ~D[2025-07-15]}
    end

    test "this_year returns full current year" do
      assert ReportPeriod.date_range_for(:this_year, @today) ==
               {~D[2025-01-01], ~D[2025-12-31]}
    end

    test "last_year returns full previous year" do
      assert ReportPeriod.date_range_for(:last_year, @today) ==
               {~D[2024-01-01], ~D[2024-12-31]}
    end
  end

  describe "as_of_date_for/2" do
    test "this_month returns today" do
      assert ReportPeriod.as_of_date_for(:this_month, @today) == ~D[2025-07-15]
    end

    test "last_month returns end of previous month" do
      assert ReportPeriod.as_of_date_for(:last_month, @today) == ~D[2025-06-30]
    end

    test "this_quarter returns today" do
      assert ReportPeriod.as_of_date_for(:this_quarter, @today) == ~D[2025-07-15]
    end

    test "last_quarter returns end of previous quarter" do
      assert ReportPeriod.as_of_date_for(:last_quarter, @today) == ~D[2025-06-30]
    end

    test "last_quarter from Q1 returns end of Q4 previous year" do
      assert ReportPeriod.as_of_date_for(:last_quarter, ~D[2025-02-15]) == ~D[2024-12-31]
    end

    test "year_to_date returns today" do
      assert ReportPeriod.as_of_date_for(:year_to_date, @today) == ~D[2025-07-15]
    end

    test "this_year returns Dec 31 of current year" do
      assert ReportPeriod.as_of_date_for(:this_year, @today) == ~D[2025-12-31]
    end

    test "last_year returns Dec 31 of previous year" do
      assert ReportPeriod.as_of_date_for(:last_year, @today) == ~D[2024-12-31]
    end
  end

  describe "parse_preset/1" do
    test "parses valid presets" do
      assert ReportPeriod.parse_preset("this_month") == :this_month
      assert ReportPeriod.parse_preset("last_month") == :last_month
      assert ReportPeriod.parse_preset("this_quarter") == :this_quarter
      assert ReportPeriod.parse_preset("last_quarter") == :last_quarter
      assert ReportPeriod.parse_preset("ytd") == :year_to_date
      assert ReportPeriod.parse_preset("year_to_date") == :year_to_date
      assert ReportPeriod.parse_preset("this_year") == :this_year
      assert ReportPeriod.parse_preset("last_year") == :last_year
      assert ReportPeriod.parse_preset("custom") == :custom
    end

    test "defaults unknown to this_month" do
      assert ReportPeriod.parse_preset("invalid") == :this_month
      assert ReportPeriod.parse_preset(nil) == :this_month
    end
  end

  describe "presets/0" do
    test "returns all preset atoms" do
      presets = ReportPeriod.presets()
      assert :this_month in presets
      assert :last_month in presets
      assert :year_to_date in presets
      assert :custom in presets
    end
  end
end
