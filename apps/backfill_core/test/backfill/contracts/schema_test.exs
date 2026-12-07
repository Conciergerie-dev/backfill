# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.SchemaTest do
  use ExUnit.Case, async: true

  # Use Customer as the reference contract for testing generated functions
  alias Backfill.Contracts.Canonical.Invoice, as: CanonicalInvoice
  alias Backfill.Contracts.Field
  alias Backfill.Contracts.Surface.{BankTransaction, Customer, JournalEntry}
  alias Backfill.Contracts.Support.AttributeContract

  describe "fields/0" do
    test "returns all fields" do
      fields = Customer.fields()
      assert is_list(fields)

      assert Enum.map(fields, & &1.name) == [
               :customer_id,
               :name,
               :email,
               :phone,
               :currency,
               :company_name,
               :description,
               :credit_limit,
               :sales_rep_id,
               :price_level_id,
               :category_ids,
               :tax_exempt,
               :tax_exempt_status,
               :tax_exempt_reason,
               :tax_exemption_certificate,
               :balance,
               :address,
               :billing_address,
               :shipping_address,
               :tax_ids,
               :source_system,
               :metadata
             ]

      assert Enum.all?(fields, &match?(%Backfill.Contracts.Field{}, &1))
    end

    test "fields are in definition order" do
      names = Customer.fields() |> Enum.map(& &1.name)
      assert hd(names) == :customer_id
      assert List.last(names) == :metadata
    end
  end

  describe "fields(:portable)" do
    test "excludes system and computed fields" do
      portable = Customer.fields(:portable)
      names = Enum.map(portable, & &1.name)
      refute :source_system in names
      refute :balance in names
      assert :name in names
      assert :customer_id in names
    end
  end

  describe "required_fields/0" do
    test "returns only required fields" do
      required = Customer.required_fields()
      names = Enum.map(required, & &1.name)
      assert :customer_id in names
      assert :name in names
      refute :email in names
    end
  end

  describe "identity_fields/0" do
    test "returns identity fields" do
      identity = Customer.identity_fields()
      names = Enum.map(identity, & &1.name)
      assert :customer_id in names
      assert length(identity) == 1
    end
  end

  describe "sortable_fields/0" do
    test "returns sortable fields" do
      sortable = Customer.sortable_fields()
      names = Enum.map(sortable, & &1.name)
      assert :name in names
      assert :email in names
      assert :balance in names
      refute :phone in names
    end
  end

  describe "table_name/0" do
    test "pluralizes correctly" do
      assert Customer.table_name() == "customers"
      assert JournalEntry.table_name() == "journal_entries"
    end
  end

  describe "csv_headers/0" do
    test "returns string headers in field order" do
      headers = Customer.csv_headers()
      assert is_list(headers)
      assert hd(headers) == "customer_id"
      assert "name" in headers
      assert "source_system" in headers
    end
  end

  describe "validate/1" do
    test "validates with string keys" do
      assert {:ok, validated} =
               Customer.validate(%{
                 "customer_id" => "C-1",
                 "name" => "Acme Corp"
               })

      assert validated["customer_id"] == "C-1"
      assert validated["name"] == "Acme Corp"
      # Defaults applied
      assert validated["currency"] == "USD"
      assert validated["metadata"] == %{}
    end

    test "validates with atom keys" do
      assert {:ok, _} =
               Customer.validate(%{
                 customer_id: "C-1",
                 name: "Acme"
               })
    end

    test "returns errors for missing required fields" do
      assert {:error, errors} = Customer.validate(%{"name" => "Acme"})
      assert errors["customer_id"] == ["can't be blank"]
    end

    test "returns errors for blank required fields" do
      assert {:error, errors} =
               Customer.validate(%{
                 "customer_id" => "",
                 "name" => "Acme"
               })

      assert errors["customer_id"] == ["can't be blank"]
    end

    test "validates enum values" do
      assert {:error, errors} =
               Customer.validate(%{
                 "customer_id" => "C-1",
                 "name" => "Acme",
                 "source_system" => "invalid"
               })

      [msg] = errors["source_system"]
      assert msg =~ "must be one of:"
    end

    test "parses typed values" do
      assert {:ok, validated} =
               Customer.validate(%{
                 "customer_id" => "C-1",
                 "name" => "Acme",
                 "tax_exempt" => "true",
                 "address" => ~s({"line1": "123 Main St"})
               })

      assert validated["tax_exempt"] == true
      assert validated["address"] == %{"line1" => "123 Main St"}
    end

    test "strips nil/blank optional fields" do
      assert {:ok, validated} =
               Customer.validate(%{
                 "customer_id" => "C-1",
                 "name" => "Acme",
                 "email" => "",
                 "phone" => nil
               })

      refute Map.has_key?(validated, "email")
      refute Map.has_key?(validated, "phone")
    end
  end

  describe "extract/2" do
    test "extracts from struct with atom keys" do
      record = %{customer_id: "C-1", name: "Acme", email: nil}
      assert Customer.extract(record, :customer_id) == "C-1"
      assert Customer.extract(record, :name) == "Acme"
      assert Customer.extract(record, :email) == nil
    end

    test "extracts from map with string keys" do
      record = %{"customer_id" => "C-1"}
      assert Customer.extract(record, :customer_id) == "C-1"
    end
  end

  describe "parse/2" do
    test "parses known field" do
      assert {:ok, true} = Customer.parse(:tax_exempt, "true")
    end

    test "returns error for unknown field" do
      assert {:error, _} = Customer.parse(:nonexistent, "value")
    end
  end

  describe "to_csv_row/1" do
    test "returns values in csv_headers order" do
      record = %{customer_id: "C-1", name: "Acme", email: "a@b.com", currency: "USD"}
      row = Customer.to_csv_row(record)
      assert is_list(row)
      assert length(row) == length(Customer.csv_headers())
      # First field is customer_id
      assert hd(row) == "C-1"
    end

    test "serializes complex types" do
      record = %{
        customer_id: "C-1",
        name: "Acme",
        address: %{"line1" => "123 Main St"},
        tax_ids: [%{"type" => "ein", "value" => "12-3456789"}]
      }

      row = Customer.to_csv_row(record)
      headers = Customer.csv_headers()
      address_idx = Enum.find_index(headers, &(&1 == "address"))
      assert Jason.decode!(Enum.at(row, address_idx)) == %{"line1" => "123 Main St"}
    end
  end

  describe "from_csv_row/2" do
    test "parses and validates a CSV row" do
      row = %{
        "customer_id" => "C-1",
        "name" => "Acme Corp",
        "email" => "acme@example.com",
        "currency" => "USD"
      }

      assert {:ok, validated} = Customer.from_csv_row(row)
      assert validated["customer_id"] == "C-1"
      assert validated["name"] == "Acme Corp"
    end

    test "returns errors for invalid CSV row" do
      row = %{"name" => "Acme"}
      assert {:error, errors} = Customer.from_csv_row(row)
      assert errors["customer_id"]
    end
  end

  describe "json_schema/0" do
    test "returns valid JSON Schema structure" do
      schema = Customer.json_schema()
      assert schema["type"] == "object"
      assert is_map(schema["properties"])
      assert is_list(schema["required"])
      assert "customer_id" in schema["required"]
      assert "name" in schema["required"]
    end

    test "excludes system fields" do
      schema = Customer.json_schema()
      refute Map.has_key?(schema["properties"], "source_system")
    end

    test "includes enum values" do
      # BankTransaction has enum on transaction_type
      schema = BankTransaction.json_schema()
      txn_type = schema["properties"]["transaction_type"]
      assert is_list(txn_type["enum"])
      assert "expense" in txn_type["enum"]
    end

    test "uses inferred docs for common identity field descriptions" do
      schema = CanonicalInvoice.json_schema()

      assert schema["properties"]["source_id"]["description"] =~ "Stable external record ID"
      assert schema["properties"]["connection_id"]["description"] =~ "tenant connection ID"
      assert schema["properties"]["document_date"]["description"] =~ "source document"
      assert schema["properties"]["effective_date"]["description"] =~ "Accounting effective date"

      assert schema["properties"]["customer_id"]["description"] ==
               "Identifier for the related customer record."

      line_properties = get_in(schema, ["properties", "lines", "items", "properties"])
      assert line_properties["line_key"]["description"] =~ "Backfill-stable key"
      assert line_properties["line_ref"]["description"] =~ "Provider-native line reference"
      assert line_properties["detail"]["description"] =~ "Typed line-detail payload"
    end
  end

  describe "module attribute contract types" do
    test "resolves module attributes into literal field types" do
      [%Field{name: :invoice_id, type: :string}, %Field{name: :lines, type: lines_type}] =
        AttributeContract.fields()

      assert {:array, {:object, nested_fields}} = lines_type
      assert Enum.all?(nested_fields, &match?(%Field{}, &1))
      assert Enum.map(nested_fields, & &1.name) == [:description, :amount]

      assert Enum.filter(nested_fields, & &1.required) |> Enum.map(& &1.name) == [
               :description,
               :amount
             ]
    end
  end

  describe "column/2" do
    test "returns column map from contract field" do
      col = Customer.column(:name, default_visible: true)
      assert col.id == "name"
      assert col.label == "Name"
      assert col.sortable == true
      assert col.default_visible == true
    end

    test "allows label override" do
      col = Customer.column(:name, label: "Full Name")
      assert col.label == "Full Name"
    end

    test "handles non-contract fields" do
      col = Customer.column(:inserted_at, label: "Created", width: "w-32")
      assert col.id == "inserted_at"
      assert col.label == "Created"
      assert col.sortable == false
      assert col.width == "w-32"
    end
  end

  describe "list_columns/0" do
    test "returns displayable columns" do
      cols = Customer.list_columns()
      ids = Enum.map(cols, & &1.id)
      # Should include non-composite, non-hidden-system fields
      assert "name" in ids
      assert "email" in ids
      # Composite fields excluded
      refute "address" in ids
      refute "billing_address" in ids
      # System field with label IS included
      assert "source_system" in ids
    end
  end

  describe "sort_options/0" do
    test "returns label/value pairs for sortable fields" do
      opts = Customer.sort_options()
      assert is_list(opts)
      assert {"Name", "name"} in opts
      assert {"Email", "email"} in opts
      # Non-sortable fields excluded
      refute Enum.any?(opts, fn {_, v} -> v == "phone" end)
    end
  end

  describe "filter_options/1" do
    test "returns options for enum fields" do
      opts = Customer.filter_options(:source_system)
      assert is_list(opts)
      assert {"Stripe", "stripe"} in opts
      assert {"Qbo", "qbo"} in opts
    end

    test "returns empty list for non-enum fields" do
      assert [] = Customer.filter_options(:name)
    end

    test "returns empty list for unknown fields" do
      assert [] = Customer.filter_options(:nonexistent)
    end
  end
end
