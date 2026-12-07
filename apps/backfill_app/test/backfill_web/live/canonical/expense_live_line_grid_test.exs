# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.ExpenseLiveLineGridTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [to_form: 1]

  alias BackfillWeb.Canonical.ExpenseLive
  alias BackfillWeb.Canonical.ExpenseLive.Form

  describe "line grid events" do
    test "toggles line-grid columns separately from list-page columns" do
      socket = socket(%{line_visible_columns: ~w(expense_account_id description amount)})

      assert {:noreply, updated} =
               ExpenseLive.handle_event("toggle_line_column", %{"key" => "tax_amount"}, socket)

      assert "tax_amount" in updated.assigns.line_visible_columns

      assert {:noreply, updated} =
               ExpenseLive.handle_event("toggle_line_column", %{"key" => "tax_amount"}, updated)

      refute "tax_amount" in updated.assigns.line_visible_columns
    end
  end

  describe "expense line form data" do
    test "validate normalizes grid line dimensions and tax fields" do
      params = %{
        "expense" => %{"currency" => "USD", "expense_date" => "2026-04-24"},
        "_target" => ["lines", "0", "tax_rate"],
        "lines" => %{
          "0" => %{
            "id" => "line_1",
            "description" => "Team lunch",
            "amount" => "100.00",
            "expense_account_id" => "acc_meals",
            "tax_rate" => "0.0825",
            "tax_status" => "taxable",
            "dimension_class" => "Operations"
          }
        }
      }

      assert {:noreply, updated} = Form.handle_validate(params, socket())
      [line, trailing] = updated.assigns.line_items

      assert line["dimensions"] == %{"class" => "Operations"}
      assert Decimal.equal?(Decimal.new(line["taxable_amount"]), Decimal.new("100.00"))
      assert Decimal.equal?(Decimal.new(line["tax_amount"]), Decimal.new("8.25"))
      assert line["tax_status"] == "taxable"
      assert trailing["description"] == ""
    end

    test "calculation draft includes native line tax fields" do
      socket =
        socket(%{
          form: to_form(%{"currency" => "USD", "expense_date" => "2026-04-24"}),
          vendors: [],
          selected_vendor_id: nil,
          line_items: [
            %{
              "id" => "line_1",
              "description" => "Team lunch",
              "amount" => "100.00",
              "expense_account_id" => "acc_meals",
              "taxable_amount" => "100.00",
              "tax_rate" => "0.0825",
              "tax_amount" => "8.25",
              "tax_status" => "taxable",
              "tax_details" => [
                %{
                  "tax_detail_ref" => "manual_tax",
                  "tax_amount" => "8.25",
                  "amount_includes_tax" => false
                }
              ]
            }
          ]
        })

      [line] = Form.build_calculation_draft(socket)["lines"]

      assert line["expense_account_id"] == "acc_meals"
      assert line["taxable_amount"] == "100.00"
      assert line["tax_rate"] == "0.0825"
      assert line["tax_amount"] == "8.25"
      assert line["tax_status"] == "taxable"
      assert [%{"tax_detail_ref" => "manual_tax"}] = line["tax_details"]
    end
  end

  defp socket(assigns \\ %{}) do
    %Phoenix.LiveView.Socket{
      assigns:
        Map.merge(
          %{
            __changed__: %{},
            line_items: [],
            form: to_form(%{}),
            vendors: [],
            selected_vendor_id: nil,
            currency: "USD",
            last_calculated_draft_hash: nil
          },
          assigns
        )
    }
  end
end
