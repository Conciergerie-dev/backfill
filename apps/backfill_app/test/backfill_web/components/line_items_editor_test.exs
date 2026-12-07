# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.LineItemsEditorTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Components.LineItemsEditor

  test "dragging a line preserves its identity and ignores stale indices" do
    a = %{"line_key" => Ecto.UUID.generate(), "amount" => "10.50"}
    b = %{"line_key" => Ecto.UUID.generate(), "amount" => ""}
    assert LineItemsEditor.reorder([a, b], 0, 1) == [b, a]
    assert LineItemsEditor.reorder([b, a], 2, 0) == [b, a]
    assert LineItemsEditor.reorder([b, a], 0, -1) == [b, a]
  end

  describe "auto_calculate_amounts/2" do
    test "fills blank amounts from quantity, rate, and discount" do
      [line] =
        LineItemsEditor.auto_calculate_amounts([
          %{
            "quantity" => "2",
            "rate" => "50.00",
            "discount_amount" => "5.00",
            "amount" => ""
          }
        ])

      assert line["amount"] == "95.00"
    end

    test "preserves an explicitly entered amount when no calculated field changed" do
      [line] =
        LineItemsEditor.auto_calculate_amounts([
          %{
            "quantity" => "2",
            "rate" => "50.00",
            "discount_amount" => "5.00",
            "amount" => "123.45"
          }
        ])

      assert line["amount"] == "123.45"
    end

    test "recalculates the targeted line when quantity, rate, or discount changes" do
      [line] =
        LineItemsEditor.auto_calculate_amounts(
          [
            %{
              "quantity" => "2",
              "rate" => "50.00",
              "discount_amount" => "5.00",
              "amount" => "123.45"
            }
          ],
          ["lines", "0", "discount_amount"]
        )

      assert line["amount"] == "95.00"
    end

    test "keeps direct amount edits authoritative for the targeted line" do
      [line] =
        LineItemsEditor.auto_calculate_amounts(
          [
            %{
              "quantity" => "2",
              "rate" => "50.00",
              "discount_amount" => "5.00",
              "amount" => "88.00"
            }
          ],
          ["lines", "0", "amount"]
        )

      assert line["amount"] == "88.00"
    end
  end

  test "calculate_line_amount subtracts discount when amount is blank" do
    amount =
      LineItemsEditor.calculate_line_amount(%{
        "quantity" => "2",
        "rate" => "50.00",
        "discount_amount" => "5.00",
        "amount" => ""
      })

    assert Decimal.eq?(amount, Decimal.new("95.00"))
  end
end
