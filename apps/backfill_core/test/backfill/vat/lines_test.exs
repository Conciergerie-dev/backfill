# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.LinesTest do
  use ExUnit.Case, async: true

  alias Backfill.Vat.{Amounts, Lines}

  defp d(value), do: Decimal.new(value)

  defp rate(rate, taxable, tax),
    do: %{rate: d(rate), taxable_amount: d(taxable), tax_amount: d(tax)}

  defp amounts(attrs) do
    Map.merge(
      %{total: nil, subtotal: nil, tax_amount: nil, breakdown: [], mention: "none"},
      attrs
    )
  end

  defp two_rates(total) do
    amounts(%{
      total: d(total),
      subtotal: d("28.18"),
      tax_amount: d("4.32"),
      breakdown: [rate("10", "18.18", "1.82"), rate("20", "10.00", "2.50")]
    })
  end

  defp build(amounts), do: Lines.build(amounts, "EUR", "Le Bistrot")
  defp line_amounts(%{lines: lines}), do: Enum.map(lines, & &1["amount"])
  defp line_types(%{lines: lines}), do: Enum.map(lines, & &1["line_type"])

  defp sum(%{lines: lines}),
    do:
      lines |> Enum.map(&Decimal.new(&1["amount"])) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

  test "two rates make two charge lines and two tax lines summing to the total" do
    result = build(two_rates("32.50"))

    assert line_amounts(result) == ["18.18", "10.00", "1.82", "2.50"]
    assert line_types(result) == [nil, nil, "tax", "tax"]
    assert result.subtotal == "28.18"
    assert result.tax_amount == "4.32"
    assert result.metadata == %{"vat_mention" => "none", "vat_to_check" => false}
  end

  test "a rounding gap within 0.05 goes to the last charge line" do
    result = build(two_rates("32.53"))

    assert Enum.at(result.lines, 1)["amount"] == "10.03"
    assert Decimal.equal?(sum(result), d("32.53"))
  end

  test "a gap above 0.05 falls back to one total line to check" do
    result = build(two_rates("33.00"))

    assert line_amounts(result) == ["33.00"]
    assert result.metadata["vat_to_check"] == true
  end

  test "subtotal and tax without breakdown make one charge line and one tax line" do
    result = build(amounts(%{total: d("120"), subtotal: d("100"), tax_amount: d("20")}))

    assert line_amounts(result) == ["100.00", "20.00"]
    refute Map.has_key?(List.last(result.lines), "tax_rate")
    assert List.last(result.lines)["line_type"] == "tax"
  end

  test "breakdown and subtotal without tax_amount are incoherent" do
    result =
      build(amounts(%{total: d("120"), subtotal: d("100"), breakdown: [rate("20", "100", "20")]}))

    assert line_amounts(result) == ["120.00"]
    assert result.metadata["vat_to_check"] == true
  end

  for {mention, status} <- [
        {"reverse_charge", "reverse_charge"},
        {"not_applicable_293b", "not_applicable"},
        {"exempt", "exempt"}
      ] do
    test "#{mention} makes one line at the total without tax line" do
      result = build(amounts(%{total: d("500"), mention: unquote(mention)}))

      assert [line] = result.lines
      assert line["amount"] == "500.00"
      assert line["tax_status"] == unquote(status)
      assert result.metadata == %{"vat_mention" => unquote(mention), "vat_to_check" => false}
      assert result.tax_amount == nil
    end
  end

  describe "a document with a no-VAT mention and VAT charged" do
    @phone_and_insurance %{
      "total_amount" => 1658.0,
      "subtotal" => 1431.5,
      "tax_amount" => 226.5,
      "tax_breakdown" => [
        %{"rate" => 20, "taxable_amount" => 1132.5, "tax_amount" => 226.5},
        %{"rate" => nil, "taxable_amount" => 299.0, "tax_amount" => 0.0}
      ],
      "vat_mention" => "exempt"
    }

    test "keeps the VAT when only one line is exempt" do
      result = @phone_and_insurance |> Amounts.from_extraction("invoice") |> build()

      assert line_amounts(result) == ["1431.50", "226.50"]
      assert result.tax_amount == "226.50"
      assert result.metadata == %{"vat_mention" => "none", "vat_to_check" => false}
    end

    test "is to check when the amounts do not add up" do
      result =
        @phone_and_insurance
        |> Map.put("total_amount", 1700.0)
        |> Amounts.from_extraction("invoice")
        |> build()

      assert line_amounts(result) == ["1700.00"]
      assert result.metadata["vat_to_check"] == true
    end

    test "keeps the VAT from the review form too" do
      params = %{"total_amount" => "120", "subtotal" => "100", "tax_amount" => "20"}

      result =
        params |> Map.put("vat_mention", "exempt") |> Amounts.from_form("invoice") |> build()

      assert result.tax_amount == "20.00"
    end

    test "keeps the mention when the VAT is zero" do
      amounts =
        Amounts.from_extraction(
          %{"total_amount" => 50, "tax_amount" => 0, "vat_mention" => "exempt"},
          "invoice"
        )

      assert amounts.mention == "exempt"
    end
  end

  test "an old extraction without vat fields is one total line to check" do
    result =
      %{"document_type" => "receipt", "receipt_total" => 9.9}
      |> Amounts.from_extraction("receipt")
      |> build()

    assert line_amounts(result) == ["9.90"]
    assert result.metadata["vat_to_check"] == true
  end

  test "a credit note keeps the sign of the total" do
    result =
      build(
        amounts(%{
          total: d("-120"),
          subtotal: d("-100"),
          tax_amount: d("-20"),
          breakdown: [rate("20", "100", "20")]
        })
      )

    assert line_amounts(result) == ["-100.00", "-20.00"]
  end

  test "an unknown rate is kept as extracted" do
    result = build(amounts(%{total: d("108.50"), breakdown: [rate("8.5", "100", "8.50")]}))

    assert Decimal.equal?(List.last(result.lines)["tax_rate"], d("8.5"))
  end

  test "from_extraction reads numbers and comma strings" do
    amounts =
      Amounts.from_extraction(
        %{
          "total_amount" => "32,50",
          "subtotal" => 28.18,
          "tax_amount" => "4.32",
          "tax_breakdown" => [
            %{"rate" => 10, "taxable_amount" => 18.18, "tax_amount" => 1.82},
            %{"rate" => 20}
          ],
          "vat_mention" => "unknown"
        },
        "invoice"
      )

    assert Decimal.equal?(amounts.total, d("32.50"))
    assert [%{rate: r}] = amounts.breakdown
    assert Decimal.equal?(r, d("10"))
    assert amounts.mention == "none"
  end

  test "from_form reads the edited rates" do
    amounts =
      Amounts.from_form(
        %{
          "total_amount" => "120",
          "vat_rates" => %{
            "0" => %{"rate" => "20", "taxable_amount" => "100", "tax_amount" => "20"}
          }
        },
        "invoice"
      )

    assert [%{rate: r}] = amounts.breakdown
    assert Decimal.equal?(r, d("20"))
  end

  test "coherent? follows the build rules" do
    assert Lines.coherent?(two_rates("32.50"), "EUR")
    refute Lines.coherent?(two_rates("33.00"), "EUR")
  end

  test "from_gross takes the VAT out of the amount paid, to the cent" do
    for {gross, rate, ht, vat} <- [
          {"-78.00", "20", "65.00", "13.00"},
          {"-9.98", "20", "8.32", "1.66"},
          {"10.55", "5.5", "10.00", "0.55"},
          {"0.01", "20", "0.01", "0.00"}
        ] do
      lines = Lines.from_gross(d(gross), d(rate), "EUR", "Busitel")
      assert [%{"amount" => ^ht}, %{"line_type" => "tax", "amount" => ^vat}] = lines
    end
  end
end
