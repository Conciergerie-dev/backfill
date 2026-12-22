# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.DocumentReviewTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Backfill.DocumentExtractionEvidence
  alias BackfillWeb.InboxLive.DocumentReview

  @lines [
    %{"description" => "Design", "quantity" => "1", "rate" => "1000.00", "amount" => "1000.00"},
    %{"description" => "Hosting", "quantity" => "2", "rate" => "125.00", "amount" => ""}
  ]

  describe "invoice extraction form" do
    test "shows draft totals from the reviewed lines" do
      doc = render_review(metadata("invoice", %{"total_amount" => 1250.0}), @lines)

      totals = doc |> LazyHTML.query_by_id("inbox-document-review-totals-panel") |> text()
      assert totals =~ "Draft totals"
      assert totals =~ ~r/Subtotal\s*\$1,250\.00/
      assert totals =~ ~r/Total amount\s*\$1,250\.00/

      assert doc |> LazyHTML.query_by_id("inbox-document-review-total-mismatch") |> Enum.empty?()
    end

    test "flags an extracted total the reviewed lines do not add up to" do
      doc = render_review(metadata("invoice", %{"total_amount" => "1350.00"}), @lines)

      assert doc |> LazyHTML.query_by_id("inbox-document-review-total-mismatch") |> text() =~
               ~r/document total is \$1,350\.00,\s*but the lines add up to \$1,250\.00/
    end

    test "confirms the uploaded PDF will be attached to the new invoice" do
      doc = render_review(metadata("invoice", %{}), @lines)

      attachment = doc |> LazyHTML.query_by_id("doc-review-source-attachment") |> text()
      assert attachment =~ "805 Software LLC-F2958C9A-89-09-18-2026.pdf"
      assert attachment =~ "0.08 MB"
      assert attachment =~ "This file will be attached to the new invoice."
    end
  end

  test "receipt form confirms the upload will be attached to the new expense" do
    doc = render_review(metadata("receipt", %{"receipt_total" => "18.75"}), [])

    assert doc |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
             "This file will be attached to the new expense."
  end

  describe "purchase and quote review" do
    @tenant %{name: "Conciergerie", legal_name: "Conciergerie Dev SAS"}
    @expense_accounts [%{id: "acct-expense", name: "Office expenses", code: "6000"}]

    test "an invoice billed to the company opens the supplier bill form" do
      doc =
        render_purchase(
          metadata("invoice", %{
            "vendor_name" => "OVH",
            "customer_name" => "CONCIERGERIE DEV",
            "invoice_date" => "2026-12-01",
            "due_date" => "2026-12-31",
            "total_amount" => "24.00"
          })
        )

      assert checked?(doc, "doc-review-direction-purchase")
      refute checked?(doc, "doc-review-direction-sale")
      assert action(doc) == "create_vendor_bill"
      assert value(doc, "doc-review-due-date") == "2026-12-31"
      assert value(doc, "doc-review-vendor-name") == "OVH"
      refute doc |> LazyHTML.query("#doc-review-expense-account") |> Enum.empty?()
    end

    test "without expense accounts the supplier bill form says how to fix it" do
      doc =
        render_component(&DocumentReview.document_review_form/1,
          task: %{
            id: Ecto.UUID.generate(),
            metadata: metadata("invoice", %{"customer_name" => "Conciergerie"})
          },
          tenant: @tenant,
          expense_accounts: [],
          document_form: %{},
          line_items: []
        )
        |> LazyHTML.from_fragment()

      assert doc |> LazyHTML.query("#doc-review-expense-account") |> Enum.empty?()
      assert text(doc |> LazyHTML.query("#doc-review-no-expense-account")) =~ "chart of accounts"
    end

    test "a supplier bill with two vat rates shows HT, VAT and the rates" do
      doc =
        render_purchase(
          metadata("invoice", %{
            "vendor_name" => "Le Bistrot",
            "customer_name" => "Conciergerie Dev",
            "total_amount" => 32.5,
            "subtotal" => 28.18,
            "tax_amount" => 4.32,
            "tax_breakdown" => [
              %{"rate" => 10, "taxable_amount" => 18.18, "tax_amount" => 1.82},
              %{"rate" => 20, "taxable_amount" => 10.0, "tax_amount" => 2.5}
            ]
          })
        )

      assert value(doc, "doc-review-subtotal") == "28.18"
      assert value(doc, "doc-review-tax-amount") == "4.32"
      refute doc |> LazyHTML.query("#doc-review-vat-rate-0") |> Enum.empty?()
      refute doc |> LazyHTML.query("#doc-review-vat-rate-1") |> Enum.empty?()
      refute doc |> LazyHTML.query("#doc-review-vat-allocation") |> Enum.empty?()
      assert doc |> LazyHTML.query("#doc-review-vat-to-check") |> Enum.empty?()
    end

    test "an incoherent vat breakdown shows the vat to check badge" do
      doc =
        render_purchase(
          metadata("invoice", %{
            "vendor_name" => "Le Bistrot",
            "customer_name" => "Conciergerie Dev",
            "total_amount" => 33.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 10.0, "tax_amount" => 2.5}]
          })
        )

      refute doc |> LazyHTML.query("#doc-review-vat-to-check") |> Enum.empty?()
    end

    test "an invoice issued by the company keeps the sales invoice form" do
      doc =
        render_purchase(
          metadata("invoice", %{
            "vendor_name" => "Conciergerie Dev SAS",
            "customer_name" => "Client X"
          })
        )

      assert checked?(doc, "doc-review-direction-sale")
      assert action(doc) == "create_invoice"
    end

    test "the reviewer can switch an invoice to a supplier bill" do
      doc =
        render_purchase(
          metadata("invoice", %{"vendor_name" => "Conciergerie", "customer_name" => "Client"}),
          %{"direction" => "purchase"}
        )

      assert action(doc) == "create_vendor_bill"
    end

    test "a quote issued by the company opens the quote form" do
      doc =
        render_purchase(
          metadata("quote", %{
            "vendor_name" => "Conciergerie Dev SAS",
            "customer_name" => "Client X",
            "quote_number" => "D-2026-014",
            "expiry_date" => "2026-12-20"
          })
        )

      assert action(doc) == "create_quote"
      assert value(doc, "doc-review-customer-name") == "Client X"
      assert value(doc, "doc-review-expires-at") == "2026-12-20"
    end

    test "an expense receipt shows HT and VAT without the allocation choice" do
      doc =
        render_purchase(
          metadata("receipt", %{
            "merchant_name" => "SNCF",
            "receipt_total" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          })
        )

      assert value(doc, "doc-review-tax-amount") == "20.0"
      refute doc |> LazyHTML.query("#doc-review-vat-rate-0") |> Enum.empty?()
      assert doc |> LazyHTML.query("#doc-review-vat-allocation") |> Enum.empty?()
    end

    test "a receipt is an expense by default and can be recorded as a supplier bill" do
      receipt = metadata("receipt", %{"merchant_name" => "OVH", "receipt_total" => "24.00"})

      doc = render_purchase(receipt)
      assert action(doc) == "create_expense"
      assert checked?(doc, "doc-review-receipt-as-expense")
      assert doc |> LazyHTML.query("#doc-review-expense-account") |> Enum.empty?()

      doc = render_purchase(receipt, %{"receipt_as" => "vendor_bill"})
      assert action(doc) == "create_receipt_bill"
      assert checked?(doc, "doc-review-receipt-as-vendor-bill")
      refute doc |> LazyHTML.query("#doc-review-expense-account") |> Enum.empty?()

      footer =
        render_component(&DocumentReview.footer_actions/1,
          task: %{id: Ecto.UUID.generate(), metadata: receipt},
          tenant: @tenant,
          document_form: %{"receipt_as" => "vendor_bill"}
        )
        |> LazyHTML.from_fragment()

      assert text(footer) =~ "Create Supplier Bill"
    end

    test "a received quote is kept as a document without a create action" do
      metadata =
        metadata("quote", %{"vendor_name" => "Plombier", "customer_name" => "Conciergerie"})

      doc = render_purchase(metadata)

      assert doc |> LazyHTML.query("input[name=action]") |> Enum.empty?()
      assert text(doc) =~ "Received quote — kept as a document"

      footer =
        render_component(&DocumentReview.footer_actions/1,
          task: %{id: Ecto.UUID.generate(), metadata: metadata},
          tenant: @tenant,
          document_form: %{}
        )
        |> LazyHTML.from_fragment()

      assert footer |> LazyHTML.query("button[type=submit]") |> Enum.empty?()
      assert text(footer) =~ "Dismiss"
    end

    test "attachment card reflects the Qonto reconciliation target on bills and receipts" do
      txn = %{
        description: "OVH SAS",
        merchant_name: "OVH",
        amount: Decimal.new("-24.00"),
        currency: "EUR",
        posted_at: ~U[2026-12-01 12:00:00Z],
        status: :posted
      }

      pending_txn = %{txn | status: :pending}

      bill_meta =
        metadata("invoice", %{
          "vendor_name" => "OVH",
          "customer_name" => "Conciergerie Dev",
          "total_amount" => "24.00"
        })

      receipt_meta = metadata("receipt", %{"merchant_name" => "OVH", "receipt_total" => "24.00"})

      bill_attach_expense =
        render_purchase(bill_meta, %{}, %{action: :attach_expense, transaction: txn})

      assert bill_attach_expense |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
               "This file will be attached to the existing expense."

      bill_attach_bill =
        render_purchase(bill_meta, %{}, %{action: :attach_bill, transaction: txn})

      assert bill_attach_bill |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
               "This file will be attached to the existing supplier bill."

      receipt_attach_expense =
        render_purchase(receipt_meta, %{}, %{action: :attach_expense, transaction: txn})

      assert receipt_attach_expense
             |> LazyHTML.query_by_id("doc-review-source-attachment")
             |> text() =~
               "This file will be attached to the existing expense."

      receipt_attach_bill =
        render_purchase(receipt_meta, %{}, %{action: :attach_bill, transaction: txn})

      assert receipt_attach_bill |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
               "This file will be attached to the existing supplier bill."

      receipt_vat_switch =
        render_purchase(receipt_meta, %{}, %{action: :vat_switch, transaction: txn})

      assert receipt_vat_switch |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
               "This file will be attached to the new supplier bill."

      receipt_vat_unset =
        render_purchase(receipt_meta, %{}, %{action: :vat_deduction_unset, transaction: txn})

      refute receipt_vat_unset |> LazyHTML.query_by_id("doc-review-source-attachment") |> text() =~
               "This file will be attached"

      receipt_link_pending_bill =
        render_purchase(
          receipt_meta,
          %{"receipt_as" => "vendor_bill"},
          %{action: :link_pending, transaction: pending_txn}
        )

      assert receipt_link_pending_bill
             |> LazyHTML.query_by_id("doc-review-source-attachment")
             |> text() =~
               "This file will be attached to the new supplier bill."

      receipt_link_pending_expense =
        render_purchase(
          receipt_meta,
          %{"receipt_as" => "expense"},
          %{action: :link_pending, transaction: pending_txn}
        )

      assert receipt_link_pending_expense
             |> LazyHTML.query_by_id("doc-review-source-attachment")
             |> text() =~
               "This file will be attached to the new expense."
    end
  end

  defp render_purchase(metadata, document_form \\ %{}, qonto_match \\ nil) do
    render_component(&DocumentReview.document_review_form/1,
      task: %{id: Ecto.UUID.generate(), metadata: metadata},
      tenant: @tenant,
      expense_accounts: @expense_accounts,
      document_form: document_form,
      line_items: [],
      qonto_match: qonto_match
    )
    |> LazyHTML.from_fragment()
  end

  defp checked?(doc, id),
    do: doc |> LazyHTML.query("##{id}[checked]") |> Enum.empty?() |> Kernel.not()

  defp action(doc),
    do: doc |> LazyHTML.query("input[name=action]") |> LazyHTML.attribute("value") |> List.first()

  defp value(doc, id),
    do: doc |> LazyHTML.query("##{id}") |> LazyHTML.attribute("value") |> List.first()

  defp render_review(metadata, line_items) do
    render_component(&DocumentReview.document_review_form/1,
      task: %{id: Ecto.UUID.generate(), metadata: metadata},
      document_form: %{},
      line_items: line_items
    )
    |> LazyHTML.from_fragment()
  end

  defp metadata(document_type, extracted) do
    Map.merge(
      %{
        "document_type" => document_type,
        "currency" => "USD",
        "filename" => "805 Software LLC-F2958C9A-89-09-18-2026.pdf",
        "content_type" => "application/pdf",
        DocumentExtractionEvidence.metadata_key() => %{"file" => %{"byte_size" => 81_234}}
      },
      extracted
    )
  end

  defp text(node), do: node |> LazyHTML.text() |> String.replace(~r/\s+/, " ")
end
