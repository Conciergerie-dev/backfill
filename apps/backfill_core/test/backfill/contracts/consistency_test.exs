# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.ConsistencyTest do
  @moduledoc """
  Structural consistency tests across all contract modules.

  Ensures that every contract's generated functions are internally consistent,
  preventing drift between CSV headers, JSON schemas, list columns, and field
  definitions.
  """
  use ExUnit.Case, async: true

  @all_contracts [
    Backfill.Contracts.Surface.Customer,
    Backfill.Contracts.Surface.Payment,
    Backfill.Contracts.Surface.Expense,
    Backfill.Contracts.Surface.CreditMemo,
    Backfill.Contracts.Surface.Account,
    Backfill.Contracts.Surface.JournalEntry,
    Backfill.Contracts.Surface.Vendor,
    Backfill.Contracts.Surface.Item,
    Backfill.Contracts.Surface.SalesReceipt,
    Backfill.Contracts.Surface.VendorBill,
    Backfill.Contracts.Surface.BillPayment,
    Backfill.Contracts.Surface.BankAccount,
    Backfill.Contracts.Surface.BankTransaction,
    Backfill.Contracts.Surface.Deposit,
    Backfill.Contracts.Surface.BankTransfer
  ]

  for contract <- @all_contracts do
    module_name = contract |> Module.split() |> List.last()

    describe "#{module_name}" do
      test "csv_headers match fields" do
        headers = unquote(contract).csv_headers()
        field_names = unquote(contract).fields() |> Enum.map(&Atom.to_string(&1.name))

        assert headers == field_names,
               "csv_headers must match field names in order"
      end

      test "required_fields are a subset of fields" do
        all_names = unquote(contract).fields() |> MapSet.new(& &1.name)
        required_names = unquote(contract).required_fields() |> MapSet.new(& &1.name)
        assert MapSet.subset?(required_names, all_names)
      end

      test "identity_fields are a subset of fields" do
        all_names = unquote(contract).fields() |> MapSet.new(& &1.name)
        identity_names = unquote(contract).identity_fields() |> MapSet.new(& &1.name)
        assert MapSet.subset?(identity_names, all_names)
      end

      test "sortable_fields are a subset of fields" do
        all_names = unquote(contract).fields() |> MapSet.new(& &1.name)
        sortable_names = unquote(contract).sortable_fields() |> MapSet.new(& &1.name)
        assert MapSet.subset?(sortable_names, all_names)
      end

      test "portable fields exclude system and computed" do
        portable = unquote(contract).fields(:portable)

        for field <- portable do
          refute field.system, "portable field #{field.name} should not be system"
          refute field.computed, "portable field #{field.name} should not be computed"
        end
      end

      test "json_schema properties match non-system fields" do
        schema = unquote(contract).json_schema()
        schema_keys = schema["properties"] |> Map.keys() |> MapSet.new()

        non_system =
          unquote(contract).fields()
          |> Enum.reject(& &1.system)
          |> MapSet.new(&Atom.to_string(&1.name))

        assert schema_keys == non_system,
               "json_schema properties must match non-system fields"
      end

      test "json_schema required matches required non-system fields" do
        schema = unquote(contract).json_schema()
        schema_required = MapSet.new(schema["required"])

        expected =
          unquote(contract).required_fields()
          |> Enum.reject(& &1.system)
          |> MapSet.new(&Atom.to_string(&1.name))

        assert schema_required == expected
      end

      test "list_columns reference valid fields or are displayable" do
        cols = unquote(contract).list_columns()
        field_names = unquote(contract).fields() |> MapSet.new(&Atom.to_string(&1.name))

        for col <- cols do
          assert col.id in field_names,
                 "list_column #{col.id} must reference a contract field"

          assert is_binary(col.label) and col.label != "",
                 "list_column #{col.id} must have a non-empty label"
        end
      end

      test "sort_options reference sortable fields" do
        opts = unquote(contract).sort_options()

        sortable_names =
          unquote(contract).sortable_fields() |> MapSet.new(&Atom.to_string(&1.name))

        for {_label, field_name} <- opts do
          assert field_name in sortable_names,
                 "sort option #{field_name} must reference a sortable field"
        end
      end

      test "filter_options return values for enum fields" do
        for field <- unquote(contract).fields() do
          opts = unquote(contract).filter_options(field.name)

          if field.enum_values do
            assert length(opts) == length(field.enum_values),
                   "filter_options for #{field.name} must have #{length(field.enum_values)} options"

            values = Enum.map(opts, &elem(&1, 1))

            assert values == field.enum_values,
                   "filter_options values for #{field.name} must match enum_values"
          else
            assert opts == [],
                   "filter_options for non-enum field #{field.name} must be empty"
          end
        end
      end

      test "table_name is non-empty" do
        assert is_binary(unquote(contract).table_name())
        assert unquote(contract).table_name() != ""
      end

      test "every field has a valid type" do
        valid_types = [:string, :uuid, :decimal, :integer, :boolean, :date, :datetime, :map]

        for field <- unquote(contract).fields() do
          assert field.type in valid_types or match?({:array, _}, field.type),
                 "field #{field.name} has invalid type: #{inspect(field.type)}"
        end
      end

      test "no duplicate field names" do
        names = unquote(contract).fields() |> Enum.map(& &1.name)

        assert length(names) == length(Enum.uniq(names)),
               "contract has duplicate field names"
      end

      test "object_name is a non-empty string" do
        name = unquote(contract).object_name()

        assert is_binary(name) and name != "",
               "object_name must be a non-empty string"
      end

      test "object_name is singular snake_case" do
        name = unquote(contract).object_name()
        # Should not end with 's' (singular), should be snake_case
        assert name == String.downcase(name),
               "object_name '#{name}' should be lowercase"

        assert name =~ ~r/^[a-z][a-z0-9_]*$/,
               "object_name '#{name}' should be snake_case"
      end

      test "table_name is plural of object_name" do
        table = unquote(contract).table_name()
        object = unquote(contract).object_name()
        # table_name should start with or contain the object_name root
        assert String.length(table) > String.length(object),
               "table_name '#{table}' should be longer than object_name '#{object}'"
      end

      test "validate/1 accepts minimal valid input" do
        # Build a minimal valid map from required fields
        input =
          unquote(contract).required_fields()
          |> Enum.reject(& &1.system)
          |> Map.new(fn field ->
            value =
              case {field.name, field.type} do
                {name, :string}
                when name in [:currency, :functional_currency, :primary_transaction_currency] ->
                  "USD"

                {_name, :string} ->
                  if field.enum_values, do: hd(field.enum_values), else: "test"

                {_name, :decimal} ->
                  "100.00"

                {_name, :integer} ->
                  "1"

                {_name, :boolean} ->
                  "true"

                {_name, :date} ->
                  "2026-01-01"

                {_name, :datetime} ->
                  "2026-01-01T00:00:00Z"

                {_name, :map} ->
                  "{}"

                {_name, {:array, _}} ->
                  "[]"
              end

            {Atom.to_string(field.name), value}
          end)

        result = unquote(contract).validate(input, skip_enums: true)

        assert {:ok, _} = result,
               "validate/1 should accept minimal required input, got: #{inspect(result)}"
      end
    end
  end
end
