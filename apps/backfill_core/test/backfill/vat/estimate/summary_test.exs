# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Estimate.SummaryTest do
  use ExUnit.Case, async: true

  alias Backfill.Vat.Estimate.Summary

  @full %{"deduction" => "full"}

  defp doc(type, taxes, opts \\ []) do
    lines =
      [%{"line_type" => "product", "amount" => "21.60"}] ++
        Enum.map(taxes, &%{"line_type" => "tax", "amount" => &1})

    metadata =
      %{}
      |> maybe_put("vat_allocation", opts[:allocation])
      |> maybe_put("vat_mention", opts[:mention])

    payload =
      %{"lines" => if(taxes == [], do: Enum.take(lines, 1), else: lines), "metadata" => metadata}
      |> maybe_put("approval_status", opts[:approval_status])

    %{document_type: type, currency: Keyword.get(opts, :currency, "EUR"), payload: payload}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp eq?(decimal, expected), do: Decimal.equal?(decimal, expected)

  test "a customer invoice adds its VAT to collected" do
    report = Summary.summarize([doc("invoice", ["4.32"])], @full, "EUR")
    assert eq?(report.collected, "4.32")
    assert report.documents == 1
  end

  test "a vendor bill under full deduction is deductible" do
    report = Summary.summarize([doc("vendor_bill", ["4.32"])], @full, "EUR")
    assert eq?(report.deductible, "4.32")
    assert eq?(report.estimate, "-4.32")
  end

  test "a partial deduction splits each tax line" do
    settings = %{"deduction" => "partial", "coefficient" => "60"}
    bill = doc("vendor_bill", ["1.82", "2.50"], allocation: "shared")
    report = Summary.summarize([bill], settings, "EUR")
    assert eq?(report.deductible, "2.59")
  end

  test "credits subtract and the estimate can be negative" do
    report =
      Summary.summarize(
        [doc("vendor_credit", ["2.50"]), doc("credit_memo", ["1.00"])],
        @full,
        "EUR"
      )

    assert eq?(report.deductible, "-2.50")
    assert eq?(report.collected, "-1.00")
    assert eq?(report.estimate, "1.50")

    report = Summary.summarize([doc("vendor_bill", ["5.00"])], @full, "EUR")
    assert eq?(report.estimate, "-5.00")
  end

  test "a reverse charge purchase is counted, not summed" do
    report = Summary.summarize([doc("vendor_bill", [], mention: "reverse_charge")], @full, "EUR")
    assert report.not_covered.reverse_charge == 1
    assert eq?(report.deductible, "0")
  end

  test "a 293 B purchase counts nowhere" do
    report =
      Summary.summarize([doc("vendor_bill", [], mention: "not_applicable_293b")], @full, "EUR")

    assert report.not_covered == %{
             unknown_vat: 0,
             reverse_charge: 0,
             deduction_unset: 0,
             other_currency: 0
           }
  end

  test "a sale with a header tax and no tax lines is collected, as the invoice pack posts it" do
    sale = %{
      document_type: "invoice",
      currency: "EUR",
      total: Decimal.new("120.00"),
      payload: %{"tax_amount" => "20.00", "lines" => [%{"amount" => "100.00"}]}
    }

    report = Summary.summarize([sale], @full, "EUR")
    assert eq?(report.collected, "20.00")
    assert report.not_covered.unknown_vat == 0
  end

  test "a purchase header tax counts only over HT lines" do
    ht = %{
      document_type: "vendor_bill",
      currency: "EUR",
      total: Decimal.new("120.00"),
      payload: %{"tax_amount" => "20.00", "lines" => [%{"amount" => "100.00"}]}
    }

    ttc = put_in(ht.payload["lines"], [%{"amount" => "120.00"}])

    assert eq?(Summary.summarize([ht], @full, "EUR").deductible, "20.00")

    report = Summary.summarize([ttc], @full, "EUR")
    assert eq?(report.deductible, "0")
    assert report.not_covered.unknown_vat == 1
  end

  test "a sale without tax lines is unknown VAT" do
    report = Summary.summarize([doc("invoice", [])], @full, "EUR")
    assert report.not_covered.unknown_vat == 1
  end

  test "purchases with VAT under an unset deduction are not deductible" do
    report = Summary.summarize([doc("vendor_bill", ["4.32"])], nil, "EUR")
    assert report.not_covered.deduction_unset == 1
    assert eq?(report.deductible, "0")
  end

  test "another currency is counted apart and not summed" do
    report = Summary.summarize([doc("vendor_bill", ["4.32"], currency: "USD")], @full, "EUR")
    assert report.not_covered.other_currency == 1
    assert report.documents == 0
    assert eq?(report.deductible, "0")
  end

  test "a draft is summed and counted" do
    report =
      Summary.summarize([doc("vendor_bill", ["4.32"], approval_status: "draft")], @full, "EUR")

    assert report.drafts == 1
    assert eq?(report.deductible, "4.32")
  end

  test "no document is zeros" do
    report = Summary.summarize([], nil, "EUR")
    assert eq?(report.estimate, "0")
    assert report.documents == 0
    assert report.currency == "EUR"
  end
end
