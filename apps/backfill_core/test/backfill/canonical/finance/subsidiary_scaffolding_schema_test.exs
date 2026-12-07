# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Finance.SubsidiaryScaffoldingSchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.SchemaArtifacts

  @schemas [
    :account,
    :item,
    :invoice,
    :credit_memo,
    :sales_receipt,
    :refund_receipt,
    :payment,
    :sales_order,
    :quote,
    :vendor_bill,
    :vendor_credit,
    :bill_payment,
    :expense,
    :purchase_order,
    :deposit,
    :bank_transfer,
    :item_receipt,
    :inventory_adjustment
  ]

  test "foundation entities and document headers expose subsidiary_id" do
    for schema_name <- @schemas do
      schema = SchemaArtifacts.read!(schema_name)

      assert get_in(schema, ["properties", "subsidiary_id", "type"]) == "string",
             "#{schema_name} schema must expose optional subsidiary_id"
    end
  end

  test "subsidiary schema artifacts stay generated from contracts" do
    for schema_name <- @schemas do
      refute SchemaArtifacts.drift?(schema_name)
    end
  end
end
