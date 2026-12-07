# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Shared.LineNormalizationTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Shared.LineNormalization

  describe "build_tax_line/1" do
    test "builds basic tax line" do
      result =
        LineNormalization.build_tax_line(%{
          line_ref: "tax_1",
          amount: Decimal.new("8.00"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive"
        })

      assert result["line_type"] == "tax"
      assert result["line_ref"] == "tax_1"
      assert result["amount"] == Decimal.new("8.00")
      assert result["source_line_ref"] == "item_1"
      assert result["metadata"]["tax_behavior"] == "exclusive"
    end

    test "builds tax line with full metadata" do
      result =
        LineNormalization.build_tax_line(%{
          line_ref: "tax_1",
          amount: Decimal.new("8.00"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          tax_rate_id: "txr_123",
          percent: 8.0,
          taxable_amount: Decimal.new("100.00"),
          jurisdiction: "California",
          jurisdiction_code: "CA",
          tax_type: "state",
          tax_code: "US-CA"
        })

      assert result["metadata"]["tax_rate_id"] == "txr_123"
      assert result["metadata"]["percent"] == 8.0
      assert result["metadata"]["taxable_amount"] == Decimal.new("100.00")
      assert result["metadata"]["jurisdiction"] == "California"
      assert result["metadata"]["jurisdiction_code"] == "CA"
    end

    test "excludes nil metadata values" do
      result =
        LineNormalization.build_tax_line(%{
          line_ref: "tax_1",
          amount: Decimal.new("8.00"),
          tax_behavior: "exclusive"
        })

      refute Map.has_key?(result["metadata"], "tax_rate_id")
      refute Map.has_key?(result["metadata"], "percent")
    end
  end

  describe "build_tax_detail/1" do
    test "builds line-scoped tax detail rows" do
      result =
        LineNormalization.build_tax_detail(%{
          tax_detail_ref: "detail_1",
          tax_name: "California state sales tax",
          tax_type: "sales",
          jurisdiction_name: "California",
          jurisdiction_level: "state",
          rate: Decimal.new("0.0725"),
          taxable_amount: "100.00",
          tax_amount: "7.25",
          amount_includes_tax: false,
          provider_key: "taxjar",
          provider_tax_rate_ref: "txr_ca",
          ship_to_ref: "ship_to_1",
          ship_from_ref: "origin_1"
        })

      assert result["tax_detail_ref"] == "detail_1"
      assert result["tax_name"] == "California state sales tax"
      assert result["jurisdiction_level"] == "state"
      assert Decimal.equal?(result["taxable_amount"], Decimal.new("100.00"))
      assert Decimal.equal?(result["tax_amount"], Decimal.new("7.25"))
      assert result["amount_includes_tax"] == false
      assert result["provider_key"] == "taxjar"
      assert result["provider_tax_rate_ref"] == "txr_ca"
      assert result["ship_to_ref"] == "ship_to_1"
      refute Map.has_key?(result, "source_line_ref")
    end
  end

  describe "build_discount_line/1" do
    test "builds basic discount line" do
      result =
        LineNormalization.build_discount_line(%{
          line_ref: "discount_1",
          amount: Decimal.new("10.00"),
          description: "10% off coupon"
        })

      assert result["line_type"] == "discount"
      assert result["line_ref"] == "discount_1"
      assert result["amount"] == Decimal.new("10.00")
      assert result["description"] == "10% off coupon"
    end

    test "builds discount line with metadata" do
      result =
        LineNormalization.build_discount_line(%{
          line_ref: "discount_1",
          amount: Decimal.new("10.00"),
          discount_type: "percent",
          percent: 10,
          coupon_code: "SAVE10"
        })

      assert result["metadata"]["discount_type"] == "percent"
      assert result["metadata"]["percent"] == 10
      assert result["metadata"]["coupon_code"] == "SAVE10"
    end
  end

  describe "build_revenue_line/1" do
    test "builds basic revenue line" do
      result =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          description: "Pro Plan",
          quantity: 1
        })

      assert result["line_type"] == "line_item"
      assert result["line_ref"] == "item_1"
      assert result["amount"] == Decimal.new("100.00")
      assert result["description"] == "Pro Plan"
      assert result["quantity"] == 1
    end

    test "builds revenue line with metadata" do
      result =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          sku: "PROD_123",
          period_start: ~U[2024-01-01 00:00:00Z],
          period_end: ~U[2024-01-31 23:59:59Z]
        })

      assert result["sku"] == "PROD_123"
      assert result["metadata"]["period_start"] == ~U[2024-01-01 00:00:00Z]
      assert result["metadata"]["period_end"] == ~U[2024-01-31 23:59:59Z]
    end

    test "builds revenue line with native tax summary fields" do
      result =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          tax_code: "standard",
          tax_amount: "8.25",
          taxable_amount: "100.00",
          tax_rate: "0.0825",
          tax_status: "taxable",
          amount_includes_tax: false
        })

      assert result["tax_code"] == "standard"
      assert Decimal.equal?(result["tax_amount"], Decimal.new("8.25"))
      assert Decimal.equal?(result["taxable_amount"], Decimal.new("100.00"))
      assert Decimal.equal?(result["tax_rate"], Decimal.new("0.0825"))
      assert result["tax_status"] == "taxable"
      assert result["amount_includes_tax"] == false
    end
  end

  describe "apply_native_tax_summary/1" do
    test "promotes simple tax lines onto parent native tax fields" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          description: "Services"
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_1",
          amount: Decimal.new("8.25"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          tax_rate_id: "txr_standard",
          percent: "8.25",
          taxable_amount: Decimal.new("100.00")
        })

      [summary_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("8.25"))
      assert Decimal.equal?(summary_line["taxable_amount"], Decimal.new("100.00"))
      assert Decimal.equal?(summary_line["tax_rate"], Decimal.new("0.0825"))
      assert summary_line["tax_code"] == "txr_standard"
      assert summary_line["tax_status"] == "taxable"
      assert summary_line["tax_exempt_reason"] == nil
      assert summary_line["amount_includes_tax"] == false

      assert [
               %{
                 "tax_detail_ref" => "item_1_tax_1",
                 "tax_amount" => tax_amount,
                 "provider_tax_rate_ref" => "txr_standard",
                 "provider_detail_ref" => "item_1_tax_1"
               }
             ] = summary_line["tax_details"]

      assert Decimal.equal?(tax_amount, Decimal.new("8.25"))
      refute Map.has_key?(hd(summary_line["tax_details"]), "source_line_ref")
    end

    test "derives aggregate rate from multiple jurisdiction rows" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00")
        })

      tax_lines = [
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_1",
          amount: Decimal.new("6.00"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          percent: "6.00",
          taxable_amount: Decimal.new("100.00")
        }),
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_2",
          amount: Decimal.new("2.25"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          percent: "2.25",
          taxable_amount: Decimal.new("100.00")
        })
      ]

      [summary_line | _tax_lines] =
        LineNormalization.apply_native_tax_summary([revenue_line | tax_lines])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("8.25"))
      assert Decimal.equal?(summary_line["taxable_amount"], Decimal.new("100.00"))
      assert Decimal.equal?(summary_line["tax_rate"], Decimal.new("0.082500"))
      assert summary_line["tax_status"] == "taxable"
    end

    test "maps zero tax rows with taxability reasons to non-taxable statuses" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00")
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_1",
          amount: Decimal.new("0.00"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          taxable_amount: Decimal.new("100.00"),
          taxability_reason: "customer_exempt"
        })

      [summary_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("0.00"))
      assert summary_line["tax_status"] == "exempt"
      assert summary_line["tax_exempt_reason"] == "customer_exempt"
    end

    test "preserves native fields already set by a connector" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          tax_amount: Decimal.new("7.50"),
          tax_rate: Decimal.new("0.075"),
          tax_status: "taxable"
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_1",
          amount: Decimal.new("8.25"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          percent: "8.25",
          taxable_amount: Decimal.new("100.00")
        })

      [summary_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("7.50"))
      assert Decimal.equal?(summary_line["tax_rate"], Decimal.new("0.075"))
      assert summary_line["tax_status"] == "taxable"
      assert Decimal.equal?(summary_line["taxable_amount"], Decimal.new("100.00"))
    end

    test "preserves and normalizes line-scoped tax details already set by a connector" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          tax_details: [
            %{
              "amount" => "8.25",
              "tax_behavior" => "exclusive",
              "tax_rate_id" => "txr_existing"
            }
          ]
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "item_1_tax_1",
          amount: Decimal.new("8.25"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          tax_rate_id: "txr_standard"
        })

      [summary_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])

      assert [
               %{
                 "tax_detail_ref" => "txr_existing",
                 "tax_amount" => tax_amount,
                 "provider_tax_rate_ref" => "txr_existing"
               }
             ] = summary_line["tax_details"]

      assert Decimal.equal?(tax_amount, Decimal.new("8.25"))
    end

    test "derives native summary fields from existing tax details without standalone tax rows" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          tax_details: [
            %{
              "tax_detail_ref" => "item_1_state",
              "tax_code" => "CA_STATE",
              "tax_amount" => "7.25",
              "taxable_amount" => "100.00",
              "rate" => "0.0725",
              "amount_includes_tax" => false
            },
            %{
              "tax_detail_ref" => "item_1_district",
              "tax_code" => "CA_DISTRICT",
              "tax_amount" => "1.00",
              "taxable_amount" => "100.00",
              "rate" => "0.0100",
              "amount_includes_tax" => false
            }
          ]
        })

      [summary_line] = LineNormalization.apply_native_tax_summary([revenue_line])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("8.25"))
      assert Decimal.equal?(summary_line["taxable_amount"], Decimal.new("100.00"))
      assert Decimal.equal?(summary_line["tax_rate"], Decimal.new("0.082500"))
      assert summary_line["tax_code"] == "CA_STATE"
      assert summary_line["tax_status"] == "taxable"
    end

    test "uses existing tax details instead of conflicting linked standalone tax rows" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00"),
          tax_details: [
            %{
              "tax_detail_ref" => "canonical_detail",
              "tax_amount" => "8.25",
              "taxable_amount" => "100.00",
              "rate" => "0.0825",
              "amount_includes_tax" => false
            }
          ]
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "legacy_tax",
          amount: Decimal.new("9.99"),
          source_line_ref: "item_1",
          tax_behavior: "exclusive",
          percent: "9.99",
          taxable_amount: Decimal.new("100.00")
        })

      [summary_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])

      assert Decimal.equal?(summary_line["tax_amount"], Decimal.new("8.25"))
      assert Decimal.equal?(summary_line["tax_rate"], Decimal.new("0.0825"))
      assert [%{"tax_detail_ref" => "canonical_detail"}] = summary_line["tax_details"]
    end

    test "leaves unattributed document-level tax rows as compatibility rows" do
      revenue_line =
        LineNormalization.build_revenue_line(%{
          line_ref: "item_1",
          amount: Decimal.new("100.00")
        })

      tax_line =
        LineNormalization.build_tax_line(%{
          line_ref: "doc_tax_1",
          amount: Decimal.new("8.25"),
          source_line_ref: nil,
          tax_behavior: "exclusive"
        })

      [^revenue_line, ^tax_line] =
        LineNormalization.apply_native_tax_summary([revenue_line, tax_line])
    end
  end

  describe "build_shipping_line/1" do
    test "builds basic shipping line" do
      result =
        LineNormalization.build_shipping_line(%{
          amount: Decimal.new("5.00"),
          description: "Standard Shipping"
        })

      assert result["line_type"] == "shipping"
      assert result["line_ref"] == "shipping_1"
      assert result["amount"] == Decimal.new("5.00")
      assert result["description"] == "Standard Shipping"
    end

    test "builds shipping line with metadata" do
      result =
        LineNormalization.build_shipping_line(%{
          line_ref: "ship_1",
          amount: Decimal.new("10.00"),
          carrier: "FedEx",
          method: "ground"
        })

      assert result["metadata"]["carrier"] == "FedEx"
      assert result["metadata"]["method"] == "ground"
    end
  end

  describe "build_handling_line/1" do
    test "builds a service line with handling provenance" do
      result =
        LineNormalization.build_handling_line(%{
          line_ref: "handling_1",
          amount: Decimal.new("2.00"),
          description: "Handling"
        })

      assert result["line_type"] == "service"
      assert result["line_ref"] == "handling_1"
      assert result["amount"] == Decimal.new("2.00")
      assert result["metadata"]["component_type"] == "handling"
      assert result["metadata"]["source_line_type"] == "handling"
    end
  end

  describe "build_fee_line/1" do
    test "builds a service line with fee provenance" do
      result =
        LineNormalization.build_fee_line(%{
          line_ref: "fee_1",
          amount: Decimal.new("3.00"),
          description: "Marketplace fee",
          fee_type: "marketplace"
        })

      assert result["line_type"] == "service"
      assert result["line_ref"] == "fee_1"
      assert result["amount"] == Decimal.new("3.00")
      assert result["metadata"]["component_type"] == "fee"
      assert result["metadata"]["source_line_type"] == "fee"
      assert result["metadata"]["fee_type"] == "marketplace"
    end
  end

  describe "emit_tax_lines/1" do
    alias Backfill.Connectors.Shared.Currency

    test "handles empty taxes list" do
      result = LineNormalization.emit_tax_lines(%{taxes: []})
      assert result == []
    end

    test "handles nil taxes" do
      result = LineNormalization.emit_tax_lines(%{taxes: nil})
      assert result == []
    end

    test "emits tax lines for per-line multiple taxes (Stripe)" do
      # Stripe amounts are in cents, so mapper must convert
      mapper = fn tax ->
        %{
          amount: Currency.minor_units_to_decimal(tax["amount"], "USD"),
          tax_rate_id: tax["tax_rate"],
          tax_behavior: if(tax["inclusive"], do: "inclusive", else: "exclusive"),
          percent: nil,
          taxable_amount: nil,
          taxability_reason: nil,
          jurisdiction: nil,
          jurisdiction_code: nil,
          tax_type: nil,
          tax_code: nil,
          calculated_by: nil,
          description: nil,
          line_ref: nil
        }
      end

      taxes = [
        %{"amount" => 600, "tax_rate" => "txr_state", "inclusive" => false},
        %{"amount" => 200, "tax_rate" => "txr_city", "inclusive" => false}
      ]

      result =
        LineNormalization.emit_tax_lines(%{
          line_ref: "sli_123",
          taxes: taxes,
          mapper: mapper
        })

      assert length(result) == 2

      [tax1, tax2] = result
      assert tax1["line_type"] == "tax"
      assert tax1["source_line_ref"] == "sli_123"
      assert tax1["amount"] == Decimal.new("6.00")
      assert tax1["metadata"]["tax_rate_id"] == "txr_state"
      assert tax1["metadata"]["tax_behavior"] == "exclusive"

      assert tax2["amount"] == Decimal.new("2.00")
      assert tax2["metadata"]["tax_rate_id"] == "txr_city"
    end

    test "emits tax lines for single tax amount" do
      # Pass a decimal amount directly (8.00 dollars)
      result =
        LineNormalization.emit_tax_lines(%{
          line_ref: "item_1",
          single_tax_amount: Decimal.new("8.00")
        })

      assert length(result) == 1
      tax = hd(result)
      assert tax["line_type"] == "tax"
      assert tax["amount"] == Decimal.new("8.00")
      assert tax["source_line_ref"] == "item_1"
    end

    test "emits no tax lines for zero single tax amount" do
      result =
        LineNormalization.emit_tax_lines(%{
          line_ref: "item_1",
          single_tax_amount: 0
        })

      assert result == []
    end

    test "emits tax lines for document-level TxnTaxDetail (QuickBooks)" do
      mapper = fn line ->
        detail = line["TaxLineDetail"] || %{}

        %{
          amount: line["Amount"],
          tax_rate_id: get_in(detail, ["TaxRateRef", "value"]),
          percent: detail["TaxPercent"],
          tax_behavior: "exclusive",
          taxable_amount: detail["NetAmountTaxable"],
          taxability_reason: nil,
          jurisdiction: nil,
          jurisdiction_code: nil,
          tax_type: nil,
          tax_code: nil,
          calculated_by: nil,
          description: nil,
          line_ref: nil
        }
      end

      txn_tax_detail = %{
        "TotalTax" => 12.50,
        "TaxLine" => [
          %{
            "Amount" => 10.00,
            "TaxLineDetail" => %{
              "TaxRateRef" => %{"value" => "5"},
              "TaxPercent" => 8
            }
          },
          %{
            "Amount" => 2.50,
            "TaxLineDetail" => %{
              "TaxRateRef" => %{"value" => "6"},
              "TaxPercent" => 2
            }
          }
        ]
      }

      result =
        LineNormalization.emit_tax_lines(%{
          taxes: txn_tax_detail,
          mapper: mapper
        })

      assert length(result) == 2

      [tax1, tax2] = result
      assert tax1["source_line_ref"] == nil
      assert Decimal.equal?(tax1["amount"], Decimal.new("10.00"))
      assert tax1["metadata"]["tax_rate_id"] == "5"
      assert tax1["metadata"]["percent"] == 8

      assert Decimal.equal?(tax2["amount"], Decimal.new("2.50"))
      assert tax2["metadata"]["tax_rate_id"] == "6"
    end

    test "emits single aggregate tax line for TotalTax only" do
      txn_tax_detail = %{
        "TotalTax" => 12.50
      }

      result =
        LineNormalization.emit_tax_lines(%{
          taxes: txn_tax_detail
        })

      assert length(result) == 1
      tax = hd(result)
      assert tax["line_type"] == "tax"
      assert Decimal.equal?(tax["amount"], Decimal.new("12.50"))
      assert tax["source_line_ref"] == nil
    end
  end

  describe "detect_tax_behavior/1" do
    test "returns tax_behavior if present" do
      assert LineNormalization.detect_tax_behavior(%{"tax_behavior" => "inclusive"}) ==
               "inclusive"

      assert LineNormalization.detect_tax_behavior(%{tax_behavior: "exclusive"}) == "exclusive"
    end

    test "returns inclusive if inclusive flag is true" do
      assert LineNormalization.detect_tax_behavior(%{"inclusive" => true}) == "inclusive"
    end

    test "returns exclusive if inclusive flag is false" do
      assert LineNormalization.detect_tax_behavior(%{"inclusive" => false}) == "exclusive"
    end

    test "defaults to exclusive" do
      assert LineNormalization.detect_tax_behavior(%{}) == "exclusive"
      assert LineNormalization.detect_tax_behavior(nil) == "exclusive"
    end
  end

  describe "filter_by_type/2" do
    test "filters lines by type" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")},
        %{"line_type" => "line_item", "amount" => Decimal.new("50.00")},
        %{"line_type" => "discount", "amount" => Decimal.new("10.00")}
      ]

      revenue = LineNormalization.filter_by_type(lines, "line_item")
      assert length(revenue) == 2

      tax = LineNormalization.filter_by_type(lines, "tax")
      assert length(tax) == 1

      discount = LineNormalization.filter_by_type(lines, "discount")
      assert length(discount) == 1

      shipping = LineNormalization.filter_by_type(lines, "shipping")
      assert shipping == []
    end
  end

  describe "sum_by_type/2" do
    test "sums amounts by line type" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")},
        %{"line_type" => "line_item", "amount" => Decimal.new("50.00")},
        %{"line_type" => "discount", "amount" => Decimal.new("10.00")}
      ]

      assert LineNormalization.sum_by_type(lines, "line_item") == Decimal.new("150.00")
      assert LineNormalization.sum_by_type(lines, "tax") == Decimal.new("8.00")
      assert LineNormalization.sum_by_type(lines, "discount") == Decimal.new("10.00")
      assert LineNormalization.sum_by_type(lines, "shipping") == Decimal.new(0)
    end
  end

  describe "ensure_unique_line_refs/1" do
    test "generates line_refs for lines without them" do
      lines = [
        %{"line_type" => "line_item", "amount" => Decimal.new("100.00")},
        %{"line_type" => "tax", "amount" => Decimal.new("8.00")}
      ]

      result = LineNormalization.ensure_unique_line_refs(lines)

      assert hd(result)["line_ref"] == "line_item_1"
      assert Enum.at(result, 1)["line_ref"] == "tax_2"
    end

    test "preserves existing line_refs" do
      lines = [
        %{
          "line_type" => "line_item",
          "line_ref" => "custom_ref",
          "amount" => Decimal.new("100.00")
        }
      ]

      result = LineNormalization.ensure_unique_line_refs(lines)

      assert hd(result)["line_ref"] == "custom_ref"
    end
  end
end
