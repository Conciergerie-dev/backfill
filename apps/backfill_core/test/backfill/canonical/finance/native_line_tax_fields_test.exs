# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.NativeLineTaxFieldsTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.Document, as: CanonicalDocument
  alias Backfill.Contracts.SchemaArtifacts

  @line_tax_fields ~w(tax_code tax_amount taxable_amount tax_rate tax_status tax_exempt_reason amount_includes_tax)
  @line_tax_detail_required ~w(tax_detail_ref tax_amount amount_includes_tax)
  @line_tax_detail_fields ~w(
    tax_detail_ref tax_name tax_type tax_code jurisdiction_name jurisdiction_code
    jurisdiction_level rate taxable_amount tax_amount amount_includes_tax provider_key
    provider_tax_rate_ref provider_detail_ref taxability_reason ship_to_ref ship_from_ref
    fulfillment_ref allocation_ref metadata
  )
  @tax_statuses ~w(taxable exempt zero_rated reverse_charge not_applicable)

  @line_bearing_schemas [
    {:credit_memo, "lines"},
    {:expense, "lines"},
    {:invoice, "lines"},
    {:purchase_order, "lines"},
    {:quote, "lines"},
    {:refund_receipt, "lines"},
    {:sales_order, "lines"},
    {:sales_receipt, "lines"},
    {:vendor_bill, "lines"},
    {:vendor_credit, "lines"}
  ]

  @canonical_documents [
    {Backfill.Canonical.CreditMemo, :base_payload, :lines, "lines"},
    {Backfill.Canonical.Expense, :expense_payload, :line_items, "lines"},
    {Backfill.Canonical.Invoice, :invoice_payload, :lines, "lines"},
    {Backfill.Canonical.PurchaseOrder, :base_payload, :lines, "lines"},
    {Backfill.Canonical.Quote, :base_payload, :lines, "lines"},
    {Backfill.Canonical.RefundReceipt, :base_payload, :line_items, "lines"},
    {Backfill.Canonical.SalesOrder, :base_payload, :lines, "lines"},
    {Backfill.Canonical.SalesReceipt, :base_payload, :line_items, "lines"},
    {Backfill.Canonical.VendorBill, :base_payload, :lines, "lines"},
    {Backfill.Canonical.VendorCredit, :base_payload, :lines, "lines"}
  ]

  test "generated line-bearing schema artifacts expose native tax fields without drift" do
    for {schema_name, line_key} <- @line_bearing_schemas do
      refute SchemaArtifacts.drift?(schema_name)

      line_properties =
        schema_name
        |> SchemaArtifacts.read!()
        |> get_in(["properties", line_key, "items", "properties"])

      for field <- @line_tax_fields do
        assert Map.has_key?(line_properties, field),
               "#{schema_name} schema is missing #{field}"
      end

      assert get_in(line_properties, ["tax_status", "enum"]) == @tax_statuses

      tax_detail_properties =
        get_in(line_properties, ["tax_details", "items", "properties"]) || %{}

      for field <- @line_tax_detail_fields do
        assert Map.has_key?(tax_detail_properties, field),
               "#{schema_name} schema line tax_details is missing #{field}"
      end

      assert get_in(line_properties, ["tax_details", "items", "required"]) ==
               @line_tax_detail_required
    end
  end

  test "canonical builders and exported maps preserve native line tax fields" do
    for {module, payload_kind, input_line_key, output_line_key} <- @canonical_documents do
      canonical =
        payload_kind
        |> payload(input_line_key)
        |> then(&module.from_payload/1)

      exported = module.to_map(canonical)
      assert [line | _] = Map.fetch!(exported, output_line_key)

      assert line["tax_code"] == "CA_STANDARD"
      assert line["tax_amount"] == "8.25"
      assert line["taxable_amount"] == "100.00"
      assert line["tax_rate"] == "0.0825"
      assert line["tax_status"] == "taxable"
      assert line["tax_exempt_reason"] == "Resale certificate"
      assert line["amount_includes_tax"] == true
      assert line["line_key"] == "line_tax_1"

      assert [
               %{
                 "tax_detail_ref" => "txr_ca_standard",
                 "tax_amount" => "8.25",
                 "taxable_amount" => "100.00",
                 "provider_tax_rate_ref" => "txr_ca_standard",
                 "amount_includes_tax" => false
               }
             ] = line["tax_details"]

      refute Map.has_key?(hd(line["tax_details"]), "source_line_ref")
    end
  end

  test "tax detail normalization accepts numeric-keyed form maps" do
    assert [
             %{
               "tax_detail_ref" => "state",
               "tax_amount" => tax_amount,
               "metadata" => %{"source" => "form"}
             },
             %{
               "tax_detail_ref" => "district",
               "tax_amount" => district_tax
             }
           ] =
             CanonicalDocument.normalize_tax_details(%{
               "1" => %{
                 "tax_detail_ref" => "district",
                 "tax_amount" => "1.00",
                 "amount_includes_tax" => false
               },
               "0" => %{
                 "tax_detail_ref" => "state",
                 "tax_amount" => "7.25",
                 "amount_includes_tax" => false,
                 "metadata" => %{"source" => "form"}
               }
             })

    assert Decimal.equal?(tax_amount, Decimal.new("7.25"))
    assert Decimal.equal?(district_tax, Decimal.new("1.00"))
  end

  defp payload(:invoice_payload, input_line_key) do
    :base_payload
    |> payload(input_line_key)
    |> Map.put(:invoice_id, "inv_tax_1")
  end

  defp payload(:expense_payload, input_line_key) do
    :base_payload
    |> payload(input_line_key)
    |> Map.put(:expense_id, "exp_tax_1")
    |> Map.put(:amount, "108.25")
  end

  defp payload(:base_payload, input_line_key) do
    %{
      id: "doc_tax_1",
      invoice_id: "inv_tax_1",
      expense_id: "exp_tax_1",
      source_id: "src_tax_1",
      source_system: "manual",
      connection_id: "conn_tax_1",
      document_number: "TAX-1",
      customer_id: "cust_tax_1",
      vendor_id: "vend_tax_1",
      status: "open",
      currency: "USD",
      total_amount: "108.25",
      amount: "108.25",
      issued_at: ~U[2026-04-01 00:00:00Z],
      due_at: nil,
      receipt_date: ~D[2026-04-01],
      refund_date: ~D[2026-04-01],
      bill_date: ~D[2026-04-01],
      credit_date: ~D[2026-04-01],
      expense_date: ~D[2026-04-01],
      dimensions: %{},
      metadata: %{}
    }
    |> Map.put(input_line_key, [native_tax_line()])
  end

  defp native_tax_line do
    %{
      "line_type" => "service",
      "line_key" => "line_tax_1",
      "description" => "Taxable service",
      "amount" => "100.00",
      "quantity" => "1",
      "unit_amount" => "100.00",
      "tax_code" => "CA_STANDARD",
      "tax_amount" => "8.25",
      "taxable_amount" => "100.00",
      "tax_rate" => "0.0825",
      "tax_status" => "taxable",
      "tax_exempt_reason" => "Resale certificate",
      "discount_amount" => "0",
      "amount_includes_tax" => true,
      "tax_details" => [
        %{
          "amount" => "8.25",
          "tax_behavior" => "exclusive",
          "tax_rate_id" => "txr_ca_standard",
          "taxable_amount" => "100.00"
        }
      ]
    }
  end
end
