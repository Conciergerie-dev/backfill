# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.RefundReceiptLiveLineGridTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [to_form: 1]

  alias BackfillWeb.Canonical.RefundReceiptLive

  describe "line grid events" do
    test "toggles line-grid columns separately from list-page columns" do
      socket = socket(%{line_visible_columns: ~w(item_id description quantity rate amount)})

      assert {:noreply, updated} =
               RefundReceiptLive.handle_event(
                 "toggle_line_column",
                 %{"key" => "tax_amount"},
                 socket
               )

      assert "tax_amount" in updated.assigns.line_visible_columns

      assert {:noreply, updated} =
               RefundReceiptLive.handle_event(
                 "toggle_line_column",
                 %{"key" => "tax_amount"},
                 updated
               )

      refute "tax_amount" in updated.assigns.line_visible_columns
    end

    test "grid item selection applies item fields and marks calculation stale" do
      socket =
        socket(%{
          items: [
            %{
              id: "item_1",
              name: "Refunded subscription",
              description: "Refunded subscription service",
              unit_price: Decimal.new("125.00")
            }
          ],
          line_items: [%{"item_id" => nil, "description" => "", "quantity" => "1", "rate" => ""}],
          last_calculated_draft_hash: "previous"
        })

      assert {:noreply, updated} =
               RefundReceiptLive.handle_event(
                 "line_item_selected",
                 %{"index" => "0", "item_id" => "item_1"},
                 socket
               )

      assert updated.assigns.calculation_stale? == true
      assert [line | _trailing] = updated.assigns.line_items
      assert line["item_id"] == "item_1"
      assert line["description"] == "Refunded subscription service"
      assert line["rate"] == "125.00"
    end

    test "grid item clear marks calculation stale" do
      socket =
        socket(%{
          line_items: [
            %{
              "item_id" => "item_1",
              "description" => "Refunded subscription service",
              "quantity" => "1",
              "rate" => "125.00"
            }
          ],
          last_calculated_draft_hash: "previous"
        })

      assert {:noreply, updated} =
               RefundReceiptLive.handle_event(
                 "line_item_selected",
                 %{"index" => "0", "item_id" => ""},
                 socket
               )

      assert updated.assigns.calculation_stale? == true
      assert [line] = updated.assigns.line_items
      assert is_nil(line["item_id"])
    end
  end

  describe "refund receipt line form data" do
    test "validate normalizes grid line dimensions and tax fields" do
      params = %{
        "refund_receipt" => %{"currency" => "USD", "refund_date" => "2026-04-24"},
        "_target" => ["lines", "0", "tax_rate"],
        "lines" => %{
          "0" => %{
            "line_ref" => "provider-refund-line-1",
            "item_id" => "item_1",
            "description" => "Returned service",
            "quantity" => "2",
            "rate" => "50.00",
            "tax_rate" => "0.0825",
            "tax_status" => "taxable",
            "dimension_class" => "Returns",
            "tax_details" => %{
              "0" => %{
                "tax_detail_ref" => "state",
                "tax_amount" => "8.25",
                "amount_includes_tax" => "false"
              }
            }
          }
        }
      }

      assert {:noreply, updated} = RefundReceiptLive.handle_event("validate", params, socket())
      [line, trailing] = updated.assigns.line_items

      assert line["amount"] == "100.00"
      assert line["line_key"] == "provider-refund-line-1"
      assert line["line_ref"] == "provider-refund-line-1"
      assert line["dimensions"] == %{"class" => "Returns"}
      assert Decimal.equal?(Decimal.new(line["taxable_amount"]), Decimal.new("100.00"))
      assert Decimal.equal?(Decimal.new(line["tax_amount"]), Decimal.new("8.25"))
      assert line["tax_status"] == "taxable"
      assert [%{"tax_detail_ref" => "state"}] = line["tax_details"]
      assert trailing["description"] == ""
      assert {:ok, _uuid} = Ecto.UUID.cast(trailing["line_ref"])
      refute trailing["line_ref"] == line["line_ref"]
    end
  end

  defp socket(assigns \\ %{}) do
    %Phoenix.LiveView.Socket{
      assigns:
        Map.merge(
          %{
            __changed__: %{},
            line_items: [],
            items: [],
            form: to_form(%{}),
            line_visible_columns: ~w(item_id description quantity rate amount),
            line_column_picker_open: false,
            last_calculated_draft_hash: nil,
            calculation_stale?: false
          },
          assigns
        )
    }
  end
end
