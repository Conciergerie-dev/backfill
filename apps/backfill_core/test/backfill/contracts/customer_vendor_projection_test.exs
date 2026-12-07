# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CustomerVendorProjectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Surface.CustomerProjectionData
  alias Backfill.Contracts.Surface.CustomerProjectionMetadata
  alias Backfill.Contracts.Surface.VendorProjectionData
  alias Backfill.Contracts.Surface.VendorProjectionMetadata

  test "serializes customer list rows through projection metadata" do
    row =
      %{
        id: Ecto.UUID.generate(),
        source_id: "cust_projection_1",
        name: "Projection Customer",
        email: "customer@example.com",
        company_name: "Acme Co",
        phone: "+15551234567",
        currency: "USD",
        credit_limit: Decimal.new("25000.00"),
        sales_rep_id: "rep_123",
        price_level_id: "enterprise",
        category_ids: ["strategic"],
        source_system: "api"
      }
      |> CustomerProjectionData.list_row()

    assert row["customer_id"] == "cust_projection_1"
    assert row["name"] == "Projection Customer"
    assert row["email"] == "customer@example.com"
    assert row["company_name"] == "Acme Co"
    assert row["credit_limit"] == "25000.00"
    assert row["sales_rep_id"] == "rep_123"
    assert row["price_level_id"] == "enterprise"
    assert row["category_ids"] == ~s(["strategic"])
    assert row["source_system"] == "api"
  end

  test "serializes vendor list rows through projection metadata" do
    default_expense_account_id = Ecto.UUID.generate()
    accounts_payable_account_id = Ecto.UUID.generate()

    row =
      %{
        id: Ecto.UUID.generate(),
        source_id: "vendor_projection_1",
        name: "Projection Vendor",
        email: "vendor@example.com",
        company_name: "Vendor Co",
        phone: "+15557654321",
        currency: "USD",
        default_expense_account_id: default_expense_account_id,
        accounts_payable_account_id: accounts_payable_account_id,
        category_ids: ["preferred"],
        source_system: "qbo"
      }
      |> VendorProjectionData.list_row()

    assert row["vendor_id"] == "vendor_projection_1"
    assert row["name"] == "Projection Vendor"
    assert row["email"] == "vendor@example.com"
    assert row["company_name"] == "Vendor Co"
    assert row["default_expense_account_id"] == default_expense_account_id
    assert row["accounts_payable_account_id"] == accounts_payable_account_id
    assert row["category_ids"] == ~s(["preferred"])
    assert row["source_system"] == "qbo"
  end

  test "customer and vendor dataset metadata expose stable CSV headers" do
    assert CustomerProjectionMetadata.csv_headers() == [
             "id",
             "name",
             "email",
             "company_name",
             "phone",
             "currency",
             "credit_limit",
             "sales_rep_id",
             "price_level_id",
             "category_ids",
             "source_system",
             "customer_id"
           ]

    assert VendorProjectionMetadata.csv_headers() == [
             "id",
             "name",
             "email",
             "company_name",
             "phone",
             "currency",
             "default_expense_account_id",
             "accounts_payable_account_id",
             "category_ids",
             "source_system",
             "vendor_id"
           ]
  end
end
