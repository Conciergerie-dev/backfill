# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.LineItemDetailTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Shared.{
    DescriptionOnlyLineDetail,
    DiscountLineDetail,
    ItemLineDetail,
    LineItemDetail,
    SubTotalLineDetail
  }

  test "derives item detail from product and service lines" do
    detail =
      LineItemDetail.from_line(
        %{
          "line_type" => "service",
          "product_id" => "item_consulting",
          "sku" => "CONSULT",
          "quantity" => "2",
          "unit_amount" => "150.00",
          "account_id" => "acct_income",
          "class_id" => "class_services",
          "location_id" => "loc_main"
        },
        :service
      )

    assert %ItemLineDetail{} = detail
    assert detail.item_id == "item_consulting"
    assert detail.sku == "CONSULT"
    assert Decimal.equal?(detail.quantity, Decimal.new("2"))
    assert Decimal.equal?(detail.unit_amount, Decimal.new("150.00"))
    assert detail.account_id == "acct_income"
    assert detail.class_id == "class_services"
    assert detail.location_id == "loc_main"
  end

  test "derives discount, subtotal, and description-only detail discriminators" do
    assert %DiscountLineDetail{type: "discount", discount_amount: amount} =
             LineItemDetail.from_line(%{"amount" => "-10.00"}, :discount)

    assert Decimal.equal?(amount, Decimal.new("-10.00"))

    assert %SubTotalLineDetail{type: "subtotal", subtotal_amount: subtotal} =
             LineItemDetail.from_line(%{"amount" => "90.00"}, :subtotal)

    assert Decimal.equal?(subtotal, Decimal.new("90.00"))

    assert %DescriptionOnlyLineDetail{type: "description_only"} =
             LineItemDetail.from_line(%{"description" => "Project phase"}, :description_only)
  end

  test "explicit detail type wins when line_type is absent" do
    assert %DiscountLineDetail{discount_percent: percent} =
             LineItemDetail.from_line(
               %{"detail" => %{"type" => "discount", "discount_percent" => "10"}},
               nil
             )

    assert Decimal.equal?(percent, Decimal.new("10"))
  end
end
