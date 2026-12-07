# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.DocumentFormTotalsTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Live.Canonical.DocumentFormTotals

  test "derives taxable amount and tax amount from amount and tax rate" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "description" => "Taxable service",
        "quantity" => "2",
        "rate" => "50.00",
        "amount" => "",
        "discount_amount" => "10.00",
        "tax_rate" => "0.0825",
        "tax_status" => "taxable"
      })

    assert line["taxable_amount"] == "90.00"
    assert line["tax_amount"] == "7.425000"
    assert line["tax_status"] == "taxable"
    assert line["tax_exempt_reason"] == ""
  end

  test "forces tax amount to zero for non-taxable statuses" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "description" => "Exempt item",
        "amount" => "100.00",
        "tax_rate" => "0.0825",
        "tax_amount" => "8.25",
        "tax_status" => "exempt",
        "tax_exempt_reason" => "Resale certificate"
      })

    assert line["taxable_amount"] == "100.00"
    assert line["tax_amount"] == "0"
    assert line["tax_status"] == "exempt"
    assert line["tax_exempt_reason"] == "Resale certificate"
  end

  test "zeroes tax for every non-taxable status while keeping taxable basis" do
    for status <- ~w(exempt zero_rated reverse_charge not_applicable) do
      line =
        DocumentFormTotals.normalize_line_tax(%{
          "description" => "Non-taxable item",
          "quantity" => "2",
          "rate" => "50.00",
          "discount_amount" => "10.00",
          "tax_rate" => "0.0825",
          "tax_amount" => "8.25",
          "tax_status" => status,
          "tax_exempt_reason" => "Documented reason"
        })

      assert line["taxable_amount"] == "90.00"
      assert line["tax_amount"] == "0"
      assert line["tax_status"] == status
      assert line["tax_exempt_reason"] == "Documented reason"
    end
  end

  test "preserves direct manual tax amount edits" do
    line =
      DocumentFormTotals.normalize_line_tax(
        %{
          "description" => "Manual tax adjustment",
          "amount" => "100.00",
          "tax_rate" => "0.0825",
          "tax_amount" => "8.00",
          "tax_status" => "taxable"
        },
        "tax_amount"
      )

    assert line["taxable_amount"] == "100.00"
    assert line["tax_amount"] == "8.00"
  end

  test "generates a manual tax detail row from summary-only tax fields" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "line_ref" => "line_1",
        "description" => "Manual tax line",
        "amount" => "100.00",
        "tax_code" => "CA",
        "tax_rate" => "0.0825",
        "tax_amount" => "8.25",
        "taxable_amount" => "100.00",
        "tax_status" => "taxable"
      })

    assert [
             %{
               "tax_detail_ref" => "line_1_manual_tax",
               "tax_name" => "Manual tax",
               "tax_code" => "CA",
               "amount_includes_tax" => false,
               "metadata" => %{"source" => "manual_summary"}
             } = detail
           ] = line["tax_details"]

    assert Decimal.eq?(detail["rate"], Decimal.new("0.0825"))
    assert Decimal.eq?(detail["taxable_amount"], Decimal.new("100.00"))
    assert Decimal.eq?(detail["tax_amount"], Decimal.new("8.25"))
  end

  test "uses existing tax detail rows as the summary tax source" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "description" => "Provider-taxed line",
        "amount" => "100.00",
        "tax_rate" => "0.05",
        "tax_amount" => "5.00",
        "tax_status" => "taxable",
        "tax_details" => [
          %{"tax_detail_ref" => "state", "tax_amount" => "7.25"},
          %{"tax_detail_ref" => "district", "tax_amount" => "1.00"}
        ]
      })

    assert line["tax_amount"] == "8.25"
    assert Decimal.eq?(DocumentFormTotals.line_tax_amount(line), Decimal.new("8.25"))
    assert Enum.map(line["tax_details"], & &1["tax_detail_ref"]) == ["state", "district"]
  end

  test "zeroes detail tax amounts for non-taxable statuses" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "description" => "Exempt provider-taxed line",
        "amount" => "100.00",
        "tax_rate" => "0.0825",
        "tax_amount" => "8.25",
        "tax_status" => "exempt",
        "tax_exempt_reason" => "Resale certificate",
        "tax_details" => [
          %{"tax_detail_ref" => "state", "tax_amount" => "8.25"}
        ]
      })

    assert line["tax_amount"] == "0"
    assert [%{"tax_amount" => tax_amount}] = line["tax_details"]
    assert Decimal.eq?(tax_amount, Decimal.new(0))
  end

  test "does not add tax fields to blank trailing rows" do
    line =
      DocumentFormTotals.normalize_line_tax(%{
        "item_id" => nil,
        "description" => "",
        "quantity" => "1",
        "rate" => "",
        "amount" => "",
        "discount_amount" => ""
      })

    refute Map.has_key?(line, "taxable_amount")
    refute Map.has_key?(line, "tax_amount")
  end
end
