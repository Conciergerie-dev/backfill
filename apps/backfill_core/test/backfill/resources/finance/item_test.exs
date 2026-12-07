# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ItemTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Item

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()

    # Create test accounts
    {:ok, income_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          name: "Sales Revenue",
          type: "income",
          source_system: "manual",
          source_id: "income_#{Ecto.UUID.generate()}",
          active: true
        },
        tenant: tenant.id
      )

    {:ok, expense_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          name: "Cost of Goods Sold",
          type: "expense",
          source_system: "manual",
          source_id: "expense_#{Ecto.UUID.generate()}",
          active: true
        },
        tenant: tenant.id
      )

    {:ok, asset_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          name: "Inventory Asset",
          type: "asset",
          source_system: "manual",
          source_id: "asset_#{Ecto.UUID.generate()}",
          active: true
        },
        tenant: tenant.id
      )

    {:ok, cogs_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          name: "COGS",
          type: "expense",
          source_system: "manual",
          source_id: "cogs_#{Ecto.UUID.generate()}",
          active: true
        },
        tenant: tenant.id
      )

    %{
      tenant: tenant,
      income_account: income_account,
      expense_account: expense_account,
      asset_account: asset_account,
      cogs_account: cogs_account
    }
  end

  describe "create action" do
    test "creates a service item that is sold", %{tenant: tenant, income_account: income_account} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Consulting Services",
        item_type: :service,
        is_sold: true,
        is_purchased: false,
        revenue_account_id: income_account.id,
        preferred_vendor_id: "vendor-preferred",
        class_id: "class-services",
        subsidiary_id: "sub-main",
        locations: [
          %{
            "location_id" => "loc-main",
            "quantity_on_hand" => "12",
            "reorder_point" => "3"
          }
        ]
      }

      assert {:ok, item} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert item.name == "Consulting Services"
      assert item.item_type == :service
      assert item.is_sold == true
      assert item.is_purchased == false
      assert item.revenue_account_id == income_account.id
      assert item.preferred_vendor_id == "vendor-preferred"
      assert item.class_id == "class-services"
      assert item.subsidiary_id == "sub-main"

      assert item.locations == [
               %{
                 "location_id" => "loc-main",
                 "quantity_on_hand" => "12",
                 "reorder_point" => "3"
               }
             ]
    end

    test "creates a service item that is purchased", %{
      tenant: tenant,
      expense_account: expense_account
    } do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Outsourced Development",
        item_type: :service,
        is_sold: false,
        is_purchased: true,
        expense_account_id: expense_account.id
      }

      assert {:ok, item} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert item.is_sold == false
      assert item.is_purchased == true
      assert item.expense_account_id == expense_account.id
    end

    test "creates an inventory item with all required accounts", ctx do
      attrs = %{
        tenant_id: ctx.tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Widget",
        item_type: :good,
        is_sold: true,
        is_purchased: true,
        track_inventory: true,
        revenue_account_id: ctx.income_account.id,
        asset_account_id: ctx.asset_account.id,
        cogs_account_id: ctx.cogs_account.id,
        quantity_on_hand: Decimal.new("100"),
        reorder_point: Decimal.new("10")
      }

      assert {:ok, item} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: ctx.tenant.id)

      assert item.item_type == :good
      assert item.track_inventory == true
      assert item.asset_account_id == ctx.asset_account.id
      assert item.cogs_account_id == ctx.cogs_account.id
      assert Decimal.equal?(item.quantity_on_hand, Decimal.new("100"))
    end

    test "creates a non-inventory good", %{
      tenant: tenant,
      income_account: income_account,
      expense_account: expense_account
    } do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Office Supplies",
        item_type: :good,
        is_sold: true,
        is_purchased: true,
        track_inventory: false,
        revenue_account_id: income_account.id,
        expense_account_id: expense_account.id
      }

      assert {:ok, item} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert item.track_inventory == false
      assert item.revenue_account_id == income_account.id
      assert item.expense_account_id == expense_account.id
    end
  end

  describe "validations" do
    test "requires income_account when is_sold is true", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Item",
        item_type: :service,
        is_sold: true,
        is_purchased: false
        # Missing revenue_account_id
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert error_contains?(error, "Revenue account is required")
    end

    test "requires expense_account when is_purchased and not tracking inventory", %{
      tenant: tenant
    } do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Item",
        item_type: :service,
        is_sold: false,
        is_purchased: true,
        track_inventory: false
        # Missing expense_account_id
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert error_contains?(error, "Expense account is required")
    end

    test "requires asset_account when tracking inventory", ctx do
      attrs = %{
        tenant_id: ctx.tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Item",
        item_type: :good,
        is_sold: true,
        is_purchased: true,
        track_inventory: true,
        revenue_account_id: ctx.income_account.id,
        cogs_account_id: ctx.cogs_account.id
        # Missing asset_account_id
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: ctx.tenant.id)

      assert error_contains?(error, "Asset account is required")
    end

    test "requires cogs_account when tracking inventory", ctx do
      attrs = %{
        tenant_id: ctx.tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Item",
        item_type: :good,
        is_sold: true,
        is_purchased: true,
        track_inventory: true,
        revenue_account_id: ctx.income_account.id,
        asset_account_id: ctx.asset_account.id
        # Missing cogs_account_id
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: ctx.tenant.id)

      assert error_contains?(error, "COGS account is required")
    end

    test "only goods can track inventory", %{
      tenant: tenant,
      income_account: income_account,
      asset_account: asset_account,
      cogs_account: cogs_account
    } do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Service",
        item_type: :service,
        is_sold: true,
        is_purchased: false,
        track_inventory: true,
        revenue_account_id: income_account.id,
        asset_account_id: asset_account.id,
        cogs_account_id: cogs_account.id
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert error_contains?(error, "Only physical goods can track inventory")
    end

    test "item must be either sold or purchased", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-#{System.unique_integer()}",
        name: "Test Item",
        item_type: :service,
        is_sold: false,
        is_purchased: false
      }

      assert {:error, error} =
               Item
               |> Ash.Changeset.for_create(:create, attrs)
               |> Ash.create(tenant: tenant.id)

      assert error_contains?(error, "Item must be either sold or purchased")
    end
  end

  describe "ingest action" do
    test "ingests a service item via canonical map", %{
      tenant: tenant,
      income_account: income_account
    } do
      canonical = %{
        "source_system" => "quickbooks",
        "source_id" => "qb-item-123",
        "name" => "Professional Services",
        "item_type" => "service",
        "is_sold" => true,
        "is_purchased" => false,
        "revenue_account_id" => income_account.id,
        "unit_price" => "150.00"
      }

      assert {:ok, item} =
               Finance.create_canonical_item(
                 %{tenant_id: tenant.id, canonical: canonical},
                 tenant: tenant.id
               )

      assert item.name == "Professional Services"
      assert item.item_type == :service
      assert item.source_system == "quickbooks"
      assert Decimal.equal?(item.unit_price, Decimal.new("150.00"))
    end

    test "maps 'product' and 'inventory' to :good item_type", %{
      tenant: tenant,
      income_account: income_account,
      expense_account: expense_account
    } do
      for type_string <- ["product", "goods", "inventory", "good"] do
        canonical = %{
          "source_system" => "test",
          "source_id" => "test-#{type_string}-#{System.unique_integer()}",
          "name" => "Test #{type_string}",
          "item_type" => type_string,
          "is_sold" => true,
          "is_purchased" => true,
          "track_inventory" => false,
          "revenue_account_id" => income_account.id,
          "expense_account_id" => expense_account.id
        }

        assert {:ok, item} =
                 Finance.create_canonical_item(
                   %{tenant_id: tenant.id, canonical: canonical},
                   tenant: tenant.id
                 )

        assert item.item_type == :good, "Expected #{type_string} to map to :good"
      end
    end
  end

  describe "read actions" do
    test "sold_items returns only items that are sold", ctx do
      # Create sold item
      {:ok, sold} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: ctx.tenant.id,
          source_system: "manual",
          source_id: "sold-#{System.unique_integer()}",
          name: "Sold Item",
          item_type: :service,
          is_sold: true,
          is_purchased: false,
          revenue_account_id: ctx.income_account.id
        })
        |> Ash.create(tenant: ctx.tenant.id)

      # Create purchased item
      {:ok, _purchased} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: ctx.tenant.id,
          source_system: "manual",
          source_id: "purchased-#{System.unique_integer()}",
          name: "Purchased Item",
          item_type: :service,
          is_sold: false,
          is_purchased: true,
          expense_account_id: ctx.expense_account.id
        })
        |> Ash.create(tenant: ctx.tenant.id)

      {:ok, sold_items} = Ash.read(Item, action: :sold_items, tenant: ctx.tenant.id)

      assert length(sold_items) == 1
      assert hd(sold_items).id == sold.id
    end

    test "inventory_items returns only items tracking inventory", ctx do
      # Create inventory item
      {:ok, inventory} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: ctx.tenant.id,
          source_system: "manual",
          source_id: "inv-#{System.unique_integer()}",
          name: "Inventory Item",
          item_type: :good,
          is_sold: true,
          is_purchased: true,
          track_inventory: true,
          revenue_account_id: ctx.income_account.id,
          asset_account_id: ctx.asset_account.id,
          cogs_account_id: ctx.cogs_account.id
        })
        |> Ash.create(tenant: ctx.tenant.id)

      # Create non-inventory item
      {:ok, _non_inv} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: ctx.tenant.id,
          source_system: "manual",
          source_id: "non-inv-#{System.unique_integer()}",
          name: "Non-Inventory Item",
          item_type: :good,
          is_sold: true,
          is_purchased: true,
          track_inventory: false,
          revenue_account_id: ctx.income_account.id,
          expense_account_id: ctx.expense_account.id
        })
        |> Ash.create(tenant: ctx.tenant.id)

      {:ok, inv_items} = Ash.read(Item, action: :inventory_items, tenant: ctx.tenant.id)

      assert length(inv_items) == 1
      assert hd(inv_items).id == inventory.id
    end
  end

  # Helper to check if error contains a message
  defp error_contains?(%Ash.Error.Invalid{errors: errors}, message) do
    Enum.any?(errors, fn error ->
      error_message = Map.get(error, :message, "")
      String.contains?(error_message, message)
    end)
  end

  defp error_contains?(_, _), do: false
end
