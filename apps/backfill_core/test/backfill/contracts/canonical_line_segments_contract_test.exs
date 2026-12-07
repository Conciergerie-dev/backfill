# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CanonicalLineSegmentsContractTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.SchemaArtifacts

  @line_fields %{
    invoice: "lines",
    credit_memo: "lines",
    sales_receipt: "lines",
    refund_receipt: "lines",
    vendor_bill: "lines",
    vendor_credit: "lines",
    expense: "lines",
    purchase_order: "lines",
    quote: "lines",
    sales_order: "lines"
  }

  test "line-bearing canonical schemas expose typed class/location fields" do
    for {schema_name, line_field} <- @line_fields do
      properties =
        schema_name
        |> SchemaArtifacts.schema!()
        |> get_in(["properties", line_field, "items", "properties"])

      assert Map.has_key?(properties, "class_id"), "#{schema_name}.#{line_field} missing class_id"

      assert Map.has_key?(properties, "location_id"),
             "#{schema_name}.#{line_field} missing location_id"

      assert Map.has_key?(properties, "dimensions"),
             "#{schema_name}.#{line_field} missing dimensions compatibility map"
    end
  end
end
