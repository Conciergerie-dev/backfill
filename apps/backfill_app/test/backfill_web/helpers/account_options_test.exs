# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.AccountOptionsTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Helpers.AccountOptions

  # Mock account struct for testing
  defmodule MockAccount do
    defstruct [:id, :name, :code, :type, :sub_type, :parent_account_id, :active]
  end

  describe "hierarchical_account_options/2" do
    test "returns flat list for accounts without hierarchy" do
      accounts = [
        %MockAccount{id: "1", name: "Cash", code: "1000", type: "asset", active: true},
        %MockAccount{
          id: "2",
          name: "Accounts Receivable",
          code: "1100",
          type: "asset",
          active: true
        }
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      assert length(result) == 2
      assert Enum.all?(result, fn opt -> opt.depth == 0 end)
      assert Enum.map(result, & &1.name) == ["1000 Cash", "1100 Accounts Receivable"]
    end

    test "nests child accounts under parents" do
      accounts = [
        %MockAccount{
          id: "1",
          name: "Office expenses",
          code: "6000",
          type: "expense",
          active: true,
          parent_account_id: nil
        },
        %MockAccount{
          id: "2",
          name: "Office expenses:Software",
          code: "6010",
          type: "expense",
          active: true,
          parent_account_id: "1"
        },
        %MockAccount{
          id: "3",
          name: "Office expenses:Supplies",
          code: "6020",
          type: "expense",
          active: true,
          parent_account_id: "1"
        }
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      assert length(result) == 3

      # Parent should come first at depth 0
      [parent, child1, child2] = result
      assert parent.depth == 0
      assert parent.name == "6000 Office expenses"
      assert parent.secondary == nil

      # Children should be at depth 1 with leaf names
      assert child1.depth == 1
      assert child1.name == "6010 Software"
      assert child1.secondary == "Office expenses"

      assert child2.depth == 1
      assert child2.name == "6020 Supplies"
      assert child2.secondary == "Office expenses"
    end

    test "handles multi-level nesting" do
      accounts = [
        %MockAccount{
          id: "1",
          name: "Travel",
          code: "6100",
          type: "expense",
          active: true,
          parent_account_id: nil
        },
        %MockAccount{
          id: "2",
          name: "Travel:Airfare",
          code: "6110",
          type: "expense",
          active: true,
          parent_account_id: "1"
        },
        %MockAccount{
          id: "3",
          name: "Travel:Airfare:Domestic",
          code: "6111",
          type: "expense",
          active: true,
          parent_account_id: "2"
        }
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      assert length(result) == 3

      [grandparent, parent, child] = result
      assert grandparent.depth == 0
      assert grandparent.name == "6100 Travel"

      assert parent.depth == 1
      assert parent.name == "6110 Airfare"
      assert parent.secondary == "Travel"

      assert child.depth == 2
      assert child.name == "6111 Domestic"
      assert child.secondary == "Travel:Airfare"
    end

    test "sorts accounts by code within each level" do
      accounts = [
        %MockAccount{id: "1", name: "Zebra", code: "9000", type: "expense", active: true},
        %MockAccount{id: "2", name: "Alpha", code: "1000", type: "expense", active: true},
        %MockAccount{id: "3", name: "Middle", code: "5000", type: "expense", active: true}
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      codes = Enum.map(result, fn opt -> String.split(opt.name) |> List.first() end)
      assert codes == ["1000", "5000", "9000"]
    end

    test "filters inactive accounts" do
      accounts = [
        %MockAccount{id: "1", name: "Active", code: "1000", type: "expense", active: true},
        %MockAccount{id: "2", name: "Inactive", code: "2000", type: "expense", active: false}
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      assert length(result) == 1
      assert hd(result).name == "1000 Active"
    end

    test "filters by account type" do
      accounts = [
        %MockAccount{
          id: "1",
          name: "Expense Account",
          code: "6000",
          type: "expense",
          active: true
        },
        %MockAccount{id: "2", name: "Asset Account", code: "1000", type: "asset", active: true}
      ]

      result = AccountOptions.hierarchical_account_options(accounts, filter_types: ["expense"])

      assert length(result) == 1
      assert hd(result).name == "6000 Expense Account"
    end

    test "excludes specific account by id" do
      accounts = [
        %MockAccount{id: "1", name: "Keep", code: "1000", type: "expense", active: true},
        %MockAccount{id: "2", name: "Exclude", code: "2000", type: "expense", active: true}
      ]

      result = AccountOptions.hierarchical_account_options(accounts, exclude_id: "2")

      assert length(result) == 1
      assert hd(result).name == "1000 Keep"
    end

    test "handles accounts without codes" do
      accounts = [
        %MockAccount{id: "1", name: "No Code Account", code: nil, type: "expense", active: true}
      ]

      result = AccountOptions.hierarchical_account_options(accounts)

      assert length(result) == 1
      assert hd(result).name == "No Code Account"
    end

    test "handles orphaned children (parent filtered out)" do
      # If parent is filtered out but child matches, child becomes root-level
      accounts = [
        %MockAccount{id: "1", name: "Parent", code: "6000", type: "asset", active: true},
        %MockAccount{
          id: "2",
          name: "Parent:Child",
          code: "6010",
          type: "expense",
          active: true,
          parent_account_id: "1"
        }
      ]

      # Filter to only expense accounts - parent is asset, child is expense
      result = AccountOptions.hierarchical_account_options(accounts, filter_types: ["expense"])

      # Child should appear as root since parent was filtered out
      assert length(result) == 1
      assert hd(result).depth == 0
    end
  end

  describe "flat_account_options/2" do
    test "returns flat list sorted by code" do
      accounts = [
        %MockAccount{id: "1", name: "Zebra", code: "9000", type: "expense", active: true},
        %MockAccount{id: "2", name: "Alpha", code: "1000", type: "expense", active: true}
      ]

      result = AccountOptions.flat_account_options(accounts)

      assert length(result) == 2
      assert Enum.map(result, & &1.name) == ["1000 Alpha", "9000 Zebra"]
    end

    test "uses leaf name for hierarchical accounts" do
      accounts = [
        %MockAccount{
          id: "1",
          name: "Office expenses:Software",
          code: "6010",
          type: "expense",
          active: true
        }
      ]

      result = AccountOptions.flat_account_options(accounts)

      # Should show leaf name with parent as secondary
      assert hd(result).name == "6010 Software"
      assert hd(result).secondary == "Office expenses"
    end
  end

  describe "grouped_account_options/2" do
    test "groups accounts by type" do
      accounts = [
        %MockAccount{id: "1", name: "Cash", code: "1000", type: "asset", active: true},
        %MockAccount{id: "2", name: "Software", code: "6000", type: "expense", active: true}
      ]

      result = AccountOptions.grouped_account_options(accounts)

      assert length(result) == 2
      {asset_label, asset_opts} = Enum.find(result, fn {label, _} -> label == "Asset" end)
      {expense_label, expense_opts} = Enum.find(result, fn {label, _} -> label == "Expense" end)

      assert asset_label == "Asset"
      assert length(asset_opts) == 1

      assert expense_label == "Expense"
      assert length(expense_opts) == 1
    end
  end
end
