# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.TransactionTotalsPanelTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.TransactionTotalsPanel

  describe "transaction_totals_panel/1" do
    test "renders zero subtotal and total when no calculation or line items are present" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          line_items: []
        )

      assert html =~ "Subtotal"
      assert html =~ "Total amount"
      assert html =~ "$0.00"
    end

    test "does not label totals as USD when currency is missing" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: nil,
          line_items: [%{"amount" => "12.34"}]
        )

      assert html =~ "Unknown currency"
      refute html =~ "$12.34"
    end

    test "falls back to subtotal-only totals when no calculation is present" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          line_items: [
            %{"description" => "Services", "quantity" => "2", "rate" => "50.00"}
          ]
        )

      assert html =~ "Draft totals"
      assert html =~ "Subtotal"
      assert html =~ "Total amount"
      assert html =~ "$100.00"
    end

    test "falls back to native line tax totals when no calculation is present" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          line_items: [
            %{"amount" => "100.00", "tax_amount" => "8.25", "tax_status" => "taxable"},
            %{"amount" => "50.00", "tax_amount" => "4.00", "tax_status" => "exempt"}
          ]
        )

      assert html =~ "Tax"
      assert html =~ "$8.25"
      assert html =~ "$158.25"
    end

    test "falls back to line-scoped tax details when no calculation is present" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          line_items: [
            %{
              "amount" => "100.00",
              "tax_status" => "taxable",
              "tax_details" => [
                %{"tax_detail_ref" => "state", "tax_amount" => "7.25"},
                %{"tax_detail_ref" => "district", "tax_amount" => "1.00"}
              ]
            }
          ]
        )

      assert html =~ "Tax"
      assert html =~ "$8.25"
      assert html =~ "$108.25"
    end

    test "renders line-scoped tax detail breakdown outside preview mode" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          line_items: [
            %{
              "description" => "Pro plan",
              "amount" => "100.00",
              "tax_status" => "taxable",
              "tax_details" => [
                %{
                  "tax_detail_ref" => "state",
                  "tax_name" => "California state sales tax",
                  "tax_amount" => "7.25",
                  "jurisdiction_name" => "California",
                  "provider_key" => "taxjar"
                },
                %{
                  "tax_detail_ref" => "district",
                  "tax_name" => "Santa Monica district tax",
                  "tax_amount" => "1.00",
                  "jurisdiction_name" => "Santa Monica",
                  "provider_key" => "taxjar"
                }
              ]
            }
          ]
        )

      assert html =~ "Line tax details"
      assert html =~ "California state sales tax"
      assert html =~ "Pro plan | California | taxjar"
      assert html =~ "Santa Monica district tax"
      assert html =~ "$7.25"
      assert html =~ "$1.00"
    end

    test "does not render line-scoped tax detail breakdown in preview mode" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          title: "Totals",
          variant: :preview,
          currency: "USD",
          line_items: [
            %{
              "description" => "Pro plan",
              "amount" => "100.00",
              "tax_details" => [
                %{"tax_name" => "California state sales tax", "tax_amount" => "7.25"}
              ]
            }
          ]
        )

      refute html =~ "Line tax details"
      refute html =~ "California state sales tax"
    end

    test "uses current line-item totals when a previous calculation is stale" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          stale: true,
          line_items: [
            %{"description" => "Services", "quantity" => "2", "rate" => "75.00"}
          ],
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "total" => "100.00"
            }
          }
        )

      assert html =~ "$150.00"
      refute html =~ "$100.00"
    end

    test "hides zero rows unless a matching accepted component exists" do
      without_component =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "tax" => "0.00",
              "total" => "100.00"
            },
            "acceptedComponents" => []
          }
        )

      refute without_component =~ "Tax"

      with_component =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "tax" => "0.00",
              "total" => "100.00"
            },
            "acceptedComponents" => [
              %{
                "id" => "tax:exempt",
                "type" => "tax",
                "label" => "Tax exempt",
                "amount" => "0.00",
                "provider" => "taxjar"
              }
            ]
          }
        )

      assert with_component =~ "Tax"
      assert with_component =~ "Tax exempt"
    end

    test "renders provider totals and breakdown for accepted components" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "shipping" => "12.00",
              "tax" => "8.25",
              "total" => "120.25"
            },
            "acceptedComponents" => [
              %{
                "id" => "shippo:ground",
                "type" => "shipping",
                "label" => "Ground shipping",
                "amount" => "12.00",
                "provider" => "shippo"
              },
              %{
                "id" => "taxjar:sales-tax",
                "type" => "tax",
                "label" => "Sales tax",
                "amount" => "8.25",
                "provider" => "taxjar"
              }
            ]
          }
        )

      assert html =~ "Shipping"
      assert html =~ "Tax"
      assert html =~ "$12.00"
      assert html =~ "$8.25"
      assert html =~ "Shipping providers"
      assert html =~ "Tax providers"
      assert html =~ "shippo"
      assert html =~ "taxjar"
    end

    test "renders subtractive rows with a negative display sign" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "discount" => "10.00",
              "withholding" => "5.00",
              "total" => "85.00"
            },
            "acceptedComponents" => [
              %{
                "id" => "discount:promo",
                "type" => "discount",
                "label" => "Promo discount",
                "amount" => "10.00",
                "provider" => "pricing"
              },
              %{
                "id" => "withholding:retention",
                "type" => "withholding",
                "label" => "Retention",
                "amount" => "5.00",
                "provider" => "tax"
              }
            ]
          }
        )

      assert html =~ "-$10.00"
      assert html =~ "-$5.00"
    end

    test "normalizes persisted snake_case calculation metadata" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Totals",
          variant: :details,
          currency: "USD",
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "shipping" => "12.00",
              "total" => "112.00"
            },
            "accepted_components" => [
              %{
                "id" => "shippo:ground",
                "type" => "shipping",
                "label" => "Ground shipping",
                "amount" => "12.00",
                "provider" => "shippo"
              }
            ],
            "warnings" => [
              %{"message" => "Carrier quote expired"}
            ]
          }
        )

      assert html =~ "Ground shipping"
      assert html =~ "Carrier quote expired"
      assert html =~ "$112.00"
    end

    test "does not expose historical shipping choices as executable controls" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          show_recalculate: true,
          show_recalculate_button: false,
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "total" => "100.00"
            },
            "shippingOptions" => [
              %{
                "id" => "ground",
                "ref" => "shippo:ground",
                "label" => "Ground",
                "amount" => "12.00",
                "provider" => "shippo"
              }
            ]
          }
        )

      refute html =~ "Shipping options"
      refute html =~ "phx-value-ref=\"shippo:ground\""
      refute html =~ "Selected"
      refute html =~ "Recalculate"
    end

    test "renders historical conflicts without retired provider actions" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          id: "totals-panel",
          title: "Draft totals",
          variant: :form,
          currency: "USD",
          show_recalculate: true,
          calculation: %{
            "totals" => %{
              "currency" => "USD",
              "subtotal" => "100.00",
              "total" => "100.00"
            },
            "conflicts" => [
              %{
                "componentType" => "tax",
                "providers" => ["provider-a", "provider-b"],
                "message" => "Multiple tax providers returned exclusive components."
              }
            ]
          }
        )

      assert html =~ "Multiple tax providers returned exclusive components."
      refute html =~ "phx-value-type=\"tax\""
      refute html =~ "phx-value-provider=\"provider-a\""
      refute html =~ "phx-value-provider=\"provider-b\""
      refute html =~ "Selected"
    end

    test "renders without DOM ids when no panel id is provided" do
      html =
        render_component(&TransactionTotalsPanel.transaction_totals_panel/1,
          title: "Totals",
          variant: :preview,
          currency: "USD",
          line_items: [
            %{"description" => "Services", "quantity" => "1", "rate" => "50.00"}
          ]
        )

      assert html =~ "Total amount"
      refute html =~ "id=\"-subtotal\""
      refute html =~ "id=\"-total\""
    end
  end
end
