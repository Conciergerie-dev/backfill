# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.InvoicePreviewTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.InvoicePreview

  describe "invoice_preview/1" do
    test "renders with minimal form data" do
      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: [],
          tenant: nil
        )

      assert html =~ "Invoice"
      assert html =~ "INV-XXXX"
      assert html =~ "Draft"
      assert html =~ "No customer selected"
      assert html =~ "No line items yet"
    end

    test "does not silently label a missing currency as USD" do
      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "INV-LEGACY",
            "status" => "draft",
            "currency" => nil,
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: [],
          tenant: nil
        )

      assert html =~ "Unknown currency"
      refute html =~ ">USD<"
    end

    test "renders with document number" do
      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "INV-2025-001",
            "status" => "open",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: [],
          tenant: nil
        )

      assert html =~ "INV-2025-001"
      assert html =~ "Open"
    end

    test "renders customer info when present" do
      customer = %{
        name: "Acme Corp",
        company_name: "Acme Corporation",
        email: "billing@acme.com",
        addresses: [
          %{
            is_default_billing: true,
            address_type: :billing,
            line1: "123 Main St",
            city: "San Francisco",
            state: "CA",
            postal_code: "94102"
          }
        ]
      }

      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "INV-001",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: customer,
          line_items: [],
          tenant: nil
        )

      assert html =~ "Acme Corp"
      assert html =~ "Acme Corporation"
      assert html =~ "123 Main St"
      assert html =~ "San Francisco"
      assert html =~ "CA"
      assert html =~ "94102"
      assert html =~ "billing@acme.com"
    end

    test "renders line items with amounts" do
      line_items = [
        %{
          "description" => "Consulting Services",
          "quantity" => "10",
          "rate" => "150.00",
          "item_id" => nil
        },
        %{
          "description" => "Software License",
          "quantity" => "1",
          "rate" => "500.00",
          "item_id" => nil
        }
      ]

      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "INV-001",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: line_items,
          tenant: nil
        )

      assert html =~ "Consulting Services"
      assert html =~ "Software License"
      assert html =~ "$1,500.00"
      assert html =~ "$500.00"
      # Total should be $2,000.00
      assert html =~ "$2,000.00"
    end

    test "handles empty line items gracefully" do
      # Empty line items (what you get with a new form)
      line_items = [
        %{
          "description" => "",
          "quantity" => "",
          "rate" => "",
          "item_id" => nil
        }
      ]

      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: line_items,
          tenant: nil
        )

      assert html =~ "No line items yet"
    end

    test "handles nil values in line items" do
      line_items = [
        %{
          "description" => nil,
          "quantity" => nil,
          "rate" => nil,
          "item_id" => nil
        }
      ]

      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => nil,
            "due_at" => nil,
            "terms" => nil
          },
          customer: nil,
          line_items: line_items,
          tenant: nil
        )

      # Should not crash with nil values
      assert html =~ "No line items yet"
    end

    test "formats different currencies correctly" do
      line_items = [
        %{"description" => "Service", "quantity" => "1", "rate" => "100.00", "item_id" => nil}
      ]

      for {currency, symbol} <- [
            {"USD", "$"},
            {"EUR", "€"},
            {"GBP", "£"},
            {"CAD", "C$"},
            {"AUD", "A$"}
          ] do
        html =
          render_component(&InvoicePreview.invoice_preview/1,
            form_data: %{
              "document_number" => "INV-001",
              "status" => "draft",
              "currency" => currency,
              "issued_at" => "2025-01-23",
              "due_at" => "2025-02-22",
              "terms" => "net_30"
            },
            customer: nil,
            line_items: line_items,
            tenant: nil
          )

        assert html =~ symbol, "Expected #{symbol} for currency #{currency}"
      end
    end

    test "renders different status badges" do
      for {status, expected_class} <- [
            {"draft", "bg-gray-100"},
            {"open", "bg-blue-100"},
            {"paid", "bg-green-100"},
            {"void", "bg-red-100"}
          ] do
        html =
          render_component(&InvoicePreview.invoice_preview/1,
            form_data: %{
              "document_number" => "",
              "status" => status,
              "currency" => "USD",
              "issued_at" => "2025-01-23",
              "due_at" => "2025-02-22",
              "terms" => "net_30"
            },
            customer: nil,
            line_items: [],
            tenant: nil
          )

        assert html =~ expected_class, "Expected #{expected_class} for status #{status}"
        assert html =~ String.capitalize(status)
      end
    end

    test "formats terms correctly" do
      for {terms, expected_label} <- [
            {"due_on_receipt", "Due on Receipt"},
            {"net_15", "Net 15"},
            {"net_30", "Net 30"},
            {"net_60", "Net 60"}
          ] do
        html =
          render_component(&InvoicePreview.invoice_preview/1,
            form_data: %{
              "document_number" => "",
              "status" => "draft",
              "currency" => "USD",
              "issued_at" => "2025-01-23",
              "due_at" => "2025-02-22",
              "terms" => terms
            },
            customer: nil,
            line_items: [],
            tenant: nil
          )

        assert html =~ expected_label
      end
    end

    test "calculates total from multiple line items" do
      line_items = [
        %{"description" => "Item 1", "quantity" => "2", "rate" => "100.00", "item_id" => nil},
        %{"description" => "Item 2", "quantity" => "3", "rate" => "50.00", "item_id" => nil},
        %{"description" => "Item 3", "quantity" => "1", "rate" => "75.00", "item_id" => nil}
      ]

      # Total: (2 * 100) + (3 * 50) + (1 * 75) = 200 + 150 + 75 = 425
      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: line_items,
          tenant: nil
        )

      assert html =~ "$425"
    end

    test "skips empty line items when calculating total" do
      line_items = [
        %{
          "description" => "Actual item",
          "quantity" => "1",
          "rate" => "100.00",
          "item_id" => nil
        },
        %{"description" => "", "quantity" => "", "rate" => "", "item_id" => nil}
      ]

      html =
        render_component(&InvoicePreview.invoice_preview/1,
          form_data: %{
            "document_number" => "",
            "status" => "draft",
            "currency" => "USD",
            "issued_at" => "2025-01-23",
            "due_at" => "2025-02-22",
            "terms" => "net_30"
          },
          customer: nil,
          line_items: line_items,
          tenant: nil
        )

      # Only the first item should count
      assert html =~ "$100"
    end
  end
end
