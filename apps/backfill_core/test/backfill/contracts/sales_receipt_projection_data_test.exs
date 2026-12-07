# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.SalesReceiptProjectionDataTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.SalesReceiptProjectionData

  test "derives rollups from current document lines when resource rollups are absent" do
    projection =
      SalesReceiptProjectionData.from_document(%{
        id: "doc_1",
        source_id: "sr_1",
        source_system: "api",
        connection_id: "conn_1",
        document_number: "SR-001",
        currency: "USD",
        total_amount: Decimal.new("115.00"),
        receipt_date: ~D[2026-04-01],
        revenue_account_id: "revenue-account-123",
        approval_status: :approved,
        metadata: %{},
        document_lines: [
          %{
            line_number: 1,
            line_type: :service,
            description: "Consulting",
            amount: Decimal.new("100.00"),
            quantity: Decimal.new("1"),
            dimensions: %{}
          },
          %{
            line_number: 2,
            line_type: :discount,
            description: "Discount",
            amount: Decimal.new("5.00"),
            quantity: Decimal.new("1"),
            dimensions: %{}
          },
          %{
            line_number: 3,
            line_type: :tax,
            description: "Tax",
            amount: Decimal.new("20.00"),
            quantity: Decimal.new("1"),
            dimensions: %{}
          }
        ]
      })

    refute Map.has_key?(projection, "totals")
    assert projection["subtotal"] == Decimal.new("100.00")
    assert projection["tax_amount"] == Decimal.new("20.00")
    assert projection["discount_amount"] == Decimal.new("5.00")
    assert projection["revenue_account_id"] == "revenue-account-123"
  end

  test "prefers calculation metadata totals over stale payload totals" do
    projection =
      SalesReceiptProjectionData.from_document(
        %{
          id: "doc_2",
          source_id: "sr_2",
          source_system: "api",
          currency: "USD",
          total_amount: Decimal.new("108.00"),
          approval_status: :approved,
          metadata: %{},
          document_lines: []
        },
        payload: %{
          "total_amount" => "108.00",
          "totals" => %{
            "subtotal" => "90.00",
            "tax" => "0.00",
            "discounts" => "0.00",
            "total" => "90.00"
          },
          "metadata" => %{
            "calculation" => %{
              "totals" => %{
                "currency" => "USD",
                "subtotal" => "100.00",
                "discount" => "0.00",
                "shipping" => "8.00",
                "tax" => "0.00",
                "fee" => "0.00",
                "duty" => "0.00",
                "withholding" => "0.00",
                "rounding" => "0.00",
                "total" => "108.00"
              }
            }
          }
        }
      )

    refute Map.has_key?(projection, "totals")
    assert projection["subtotal"] == "100.00"
    assert projection["tax_amount"] == "0.00"
    assert projection["discount_amount"] == "0.00"
  end

  test "prefers deterministic line-derived rollups over payload totals when lines are present" do
    projection =
      SalesReceiptProjectionData.from_document(
        %{
          id: "doc_3",
          source_id: "sr_3",
          source_system: "api",
          currency: "USD",
          total_amount: Decimal.new("115.00"),
          approval_status: :approved,
          metadata: %{},
          document_lines: [
            %{
              line_number: 1,
              line_type: :service,
              description: "Consulting",
              amount: Decimal.new("100.00"),
              quantity: Decimal.new("1"),
              dimensions: %{}
            },
            %{
              line_number: 2,
              line_type: :discount,
              description: "Discount",
              amount: Decimal.new("5.00"),
              quantity: Decimal.new("1"),
              dimensions: %{}
            },
            %{
              line_number: 3,
              line_type: :tax,
              description: "Tax",
              amount: Decimal.new("20.00"),
              quantity: Decimal.new("1"),
              dimensions: %{}
            }
          ]
        },
        payload: %{
          "totals" => %{
            "subtotal" => "999.00",
            "tax" => "0.00",
            "discounts" => "0.00",
            "total" => "999.00"
          }
        }
      )

    refute Map.has_key?(projection, "totals")
    assert projection["subtotal"] == Decimal.new("100.00")
    assert projection["tax_amount"] == Decimal.new("20.00")
    assert projection["discount_amount"] == Decimal.new("5.00")
  end
end
