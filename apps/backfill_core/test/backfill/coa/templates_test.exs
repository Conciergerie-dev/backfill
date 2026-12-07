# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.COA.TemplatesTest do
  use ExUnit.Case, async: true

  alias Backfill.COA.Templates

  describe "list_templates/0" do
    test "returns a list of templates" do
      templates = Templates.list_templates()

      assert is_list(templates)
      assert length(templates) >= 4
    end

    test "each template has required metadata fields" do
      for template <- Templates.list_templates() do
        assert is_binary(template.key), "template missing key"
        assert is_binary(template.name), "template missing name"
        assert is_binary(template.description), "template missing description"
        assert is_list(template.accounts), "template missing accounts"
        assert is_integer(template.account_count), "template missing account_count"
        assert template.account_count > 0
      end
    end

    test "includes all expected template keys" do
      keys = Templates.list_templates() |> Enum.map(& &1.key)

      assert "saas" in keys
      assert "ecommerce" in keys
      assert "services" in keys
      assert "marketplace" in keys
    end

    test "account_count matches actual account list length" do
      for template <- Templates.list_templates() do
        assert template.account_count == length(template.accounts),
               "#{template.key}: account_count #{template.account_count} != #{length(template.accounts)}"
      end
    end
  end

  describe "get_template/1" do
    test "returns template for valid key" do
      template = Templates.get_template("saas")
      assert template != nil
      assert is_list(template.accounts)
    end

    test "returns nil for unknown key" do
      assert Templates.get_template("nonexistent") == nil
    end

    test "each template has structured accounts" do
      for key <- ~w(saas ecommerce services marketplace) do
        template = Templates.get_template(key)

        for account <- template.accounts do
          assert is_binary(account.code), "#{key}: account missing code"
          assert is_binary(account.name), "#{key}: account missing name"
          assert is_binary(account.type), "#{key}: account missing type"
          assert is_binary(account.sub_type), "#{key}: account missing sub_type"
          assert account.type in ~w(asset liability equity revenue expense)
        end
      end
    end

    test "all templates include common equity accounts" do
      for key <- ~w(saas ecommerce services marketplace) do
        template = Templates.get_template(key)
        account_names = Enum.map(template.accounts, & &1.name)

        assert "Owner's Equity" in account_names, "#{key} missing Owner's Equity"
        assert "Retained Earnings" in account_names, "#{key} missing Retained Earnings"
      end
    end

    test "saas template includes subscription-specific accounts" do
      template = Templates.get_template("saas")
      account_names = Enum.map(template.accounts, & &1.name)

      assert "Subscription Revenue" in account_names
      assert "Stripe Processing Fees" in account_names
    end

    test "ecommerce template includes inventory-specific accounts" do
      template = Templates.get_template("ecommerce")
      account_names = Enum.map(template.accounts, & &1.name)

      assert "Inventory" in account_names
      assert "Cost of Goods Sold" in account_names
    end

    test "templates keep Sales Tax Payable on the configured tax slot code" do
      for key <- ~w(saas ecommerce services marketplace) do
        template = Templates.get_template(key)
        account = Enum.find(template.accounts, &(&1.name == "Sales Tax Payable"))

        assert account.code == "2200", "#{key}: Sales Tax Payable should use code 2200"
        assert account.slot == "tax", "#{key}: Sales Tax Payable should assign the tax slot"
      end
    end

    test "templates include dedicated shipping slots" do
      for key <- ~w(saas ecommerce services marketplace) do
        template = Templates.get_template(key)
        shipping_income = Enum.find(template.accounts, &(&1.slot == "shipping_income"))
        shipping_cost = Enum.find(template.accounts, &(&1.slot == "shipping_cost"))

        assert shipping_income.name == "Shipping Income"
        assert shipping_income.type == "revenue"
        assert shipping_cost.name == "Shipping & Fulfillment Costs"
        assert shipping_cost.type == "expense"
      end
    end

    test "templates include dedicated realized and unrealized FX slots" do
      for %{key: key} <- Templates.list_templates() do
        accounts = Templates.get_template(key).accounts

        assert Enum.find(accounts, &(&1.slot == "realized_fx_gain")),
               "#{key}: missing realized FX gain account"

        assert Enum.find(accounts, &(&1.slot == "realized_fx_loss")),
               "#{key}: missing realized FX loss account"

        assert Enum.find(accounts, &(&1.slot == "unrealized_fx_gain")),
               "#{key}: missing unrealized FX gain account"

        assert Enum.find(accounts, &(&1.slot == "unrealized_fx_loss")),
               "#{key}: missing unrealized FX loss account"
      end
    end
  end

  describe "get_template_accounts/1" do
    test "returns account list for valid template" do
      accounts = Templates.get_template_accounts("saas")
      assert is_list(accounts)
      assert length(accounts) > 0
    end

    test "returns empty list for unknown template" do
      assert Templates.get_template_accounts("nonexistent") == []
    end

    test "returns same accounts as get_template" do
      template = Templates.get_template("services")
      accounts = Templates.get_template_accounts("services")
      assert accounts == template.accounts
    end
  end

  describe "required_slots/1" do
    test "returns list of non-nil slots for template" do
      slots = Templates.required_slots("saas")
      assert is_list(slots)
      assert length(slots) > 0
      assert Enum.all?(slots, &is_binary/1)
    end

    test "includes core slots" do
      slots = Templates.required_slots("saas")

      assert "cash" in slots
      assert "revenue" in slots
      assert "expense" in slots
    end

    test "returns empty list for unknown template" do
      assert Templates.required_slots("nonexistent") == []
    end

    test "does not include nil slots" do
      for key <- ~w(saas ecommerce services marketplace) do
        slots = Templates.required_slots(key)
        refute nil in slots, "#{key} has nil in required_slots"
      end
    end

    test "returns unique slots" do
      for key <- ~w(saas ecommerce services marketplace) do
        slots = Templates.required_slots(key)
        assert slots == Enum.uniq(slots), "#{key} has duplicate slots"
      end
    end
  end

  describe "all_slots/0" do
    test "returns list of valid slot names" do
      slots = Templates.all_slots()
      assert is_list(slots)
      assert length(slots) > 0
    end
  end
end
