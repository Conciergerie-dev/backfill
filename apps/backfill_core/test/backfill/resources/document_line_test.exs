# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.DocumentLineTest do
  use ExUnit.Case, async: true

  alias Backfill.Resources.DocumentLine

  test "from_canonical_line hydrates native tax fields into dimensions" do
    changeset =
      Ash.Changeset.for_create(DocumentLine, :from_canonical_line, %{
        tenant_id: Ash.UUID.generate(),
        document_id: Ash.UUID.generate(),
        version_id: Ash.UUID.generate(),
        line: %{
          "line_number" => 1,
          "line_type" => "service",
          "description" => "Taxable service",
          "amount" => "100.00",
          "quantity" => "1",
          "tax_code" => "CA_STANDARD",
          "tax_amount" => "8.25",
          "taxable_amount" => "100.00",
          "tax_rate" => "0.0825",
          "tax_status" => "taxable",
          "tax_exempt_reason" => "Resale certificate",
          "amount_includes_tax" => false,
          "account_id" => "acc_returns",
          "class_id" => "class_returns",
          "location_id" => "loc_warehouse",
          "discount_amount" => "5.00",
          "received_quantity" => "4",
          "billed_quantity" => "2",
          "detail" => %{"type" => "item", "item_id" => "item_returns"},
          "dimensions" => %{"class" => "Returns"},
          "tax_details" => [
            %{
              "tax_detail_ref" => "tax_1",
              "tax_amount" => "8.25",
              "amount_includes_tax" => false
            }
          ]
        }
      })

    dimensions = Ash.Changeset.get_attribute(changeset, :dimensions)

    assert dimensions["tax_code"] == "CA_STANDARD"
    assert dimensions["tax_amount"] == "8.25"
    assert dimensions["taxable_amount"] == "100.00"
    assert dimensions["tax_rate"] == "0.0825"
    assert dimensions["tax_status"] == "taxable"
    assert dimensions["tax_exempt_reason"] == "Resale certificate"
    assert dimensions["amount_includes_tax"] == false
    assert dimensions["account_id"] == "acc_returns"
    assert dimensions["class_id"] == "class_returns"
    assert dimensions["location_id"] == "loc_warehouse"
    assert dimensions["discount_amount"] == "5.00"
    assert dimensions["received_quantity"] == "4"
    assert dimensions["billed_quantity"] == "2"
    assert dimensions["detail"] == %{"type" => "item", "item_id" => "item_returns"}
    assert dimensions["class"] == "Returns"
    assert [%{"tax_detail_ref" => "tax_1"}] = dimensions["tax_details"]
  end
end
