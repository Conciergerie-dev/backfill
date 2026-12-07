# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AccountResolverTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Policies.AccountResolver
  alias Backfill.Resources.Finance.Item

  import Backfill.TenantsFixtures

  describe "resolve/4 - tier 1: explicit account_id" do
    test "uses explicit account_id from line (string key)" do
      explicit_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()
      line = %{"account_id" => explicit_id, "product_id" => "some-product"}

      assert AccountResolver.resolve(line, :revenue, slot_id) == explicit_id
    end

    test "uses explicit account_id from line (atom key)" do
      explicit_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()
      line = %{account_id: explicit_id}

      assert AccountResolver.resolve(line, :revenue, slot_id) == explicit_id
    end

    test "supports custom account_id_key option" do
      explicit_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()
      line = %{"expense_account_id" => explicit_id}

      assert AccountResolver.resolve(line, :expense, slot_id,
               account_id_key: "expense_account_id"
             ) == explicit_id
    end

    test "ignores empty string account_id" do
      slot_id = Ecto.UUID.generate()
      line = %{"account_id" => ""}

      assert AccountResolver.resolve(line, :revenue, slot_id) == slot_id
    end
  end

  describe "resolve/4 - tier 2: product catalog lookup" do
    test "uses a captured item cache without requiring a tenant lookup" do
      product_id = "captured-sku"
      item = %Item{id: Ecto.UUID.generate(), source_id: product_id}

      assert %{^product_id => ^item} =
               AccountResolver.cache_for_lines(
                 %{item_cache: %{product_id => item}},
                 nil,
                 [%{"product_id" => product_id}]
               )
    end

    test "resolves revenue account from item cache" do
      revenue_id = Ecto.UUID.generate()
      product_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()

      item = %Item{id: product_id, revenue_account_id: revenue_id}
      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) ==
               revenue_id
    end

    test "resolves expense account from item cache" do
      expense_id = Ecto.UUID.generate()
      product_id = "source-id-123"
      slot_id = Ecto.UUID.generate()

      item = %Item{
        id: Ecto.UUID.generate(),
        source_id: product_id,
        expense_account_id: expense_id
      }

      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :expense, slot_id, item_cache: item_cache) ==
               expense_id
    end

    test "resolves asset account from item cache" do
      asset_id = Ecto.UUID.generate()
      product_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()

      item = %Item{id: product_id, asset_account_id: asset_id}
      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :asset, slot_id, item_cache: item_cache) == asset_id
    end

    test "resolves cogs account from item cache" do
      cogs_id = Ecto.UUID.generate()
      product_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()

      item = %Item{id: product_id, cogs_account_id: cogs_id}
      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :cogs, slot_id, item_cache: item_cache) == cogs_id
    end

    test "falls through to slot when item has no account for role" do
      product_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()

      item = %Item{id: product_id, revenue_account_id: nil}
      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) == slot_id
    end

    test "falls through to slot when product_id not in cache" do
      slot_id = Ecto.UUID.generate()
      item_cache = %{}

      line = %{"product_id" => "unknown-product"}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) == slot_id
    end

    test "uses item_id as fallback for product_id" do
      revenue_id = Ecto.UUID.generate()
      item_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()

      item = %Item{id: item_id, revenue_account_id: revenue_id}
      item_cache = %{item_id => item}

      line = %{"item_id" => item_id}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) ==
               revenue_id
    end
  end

  describe "resolve/4 - tier 3: slot fallback" do
    test "returns slot_account_id when no explicit or product account" do
      slot_id = Ecto.UUID.generate()
      line = %{"description" => "Generic line"}

      assert AccountResolver.resolve(line, :revenue, slot_id) == slot_id
    end

    test "returns nil when slot_account_id is nil" do
      line = %{"description" => "No account anywhere"}

      assert AccountResolver.resolve(line, :revenue, nil) == nil
    end
  end

  describe "resolve/4 - tier priority" do
    test "explicit account_id wins over product and slot" do
      explicit_id = Ecto.UUID.generate()
      product_revenue_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()
      product_id = Ecto.UUID.generate()

      item = %Item{id: product_id, revenue_account_id: product_revenue_id}
      item_cache = %{product_id => item}

      line = %{"account_id" => explicit_id, "product_id" => product_id}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) ==
               explicit_id
    end

    test "product account wins over slot" do
      product_revenue_id = Ecto.UUID.generate()
      slot_id = Ecto.UUID.generate()
      product_id = Ecto.UUID.generate()

      item = %Item{id: product_id, revenue_account_id: product_revenue_id}
      item_cache = %{product_id => item}

      line = %{"product_id" => product_id}

      assert AccountResolver.resolve(line, :revenue, slot_id, item_cache: item_cache) ==
               product_revenue_id
    end
  end

  describe "load_item_cache/2" do
    setup do
      tenant = tenant_fixture()

      {:ok, revenue_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Revenue",
            type: "income",
            source_system: "manual",
            source_id: "rev_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, expense_account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Expense",
            type: "expense",
            source_system: "manual",
            source_id: "exp_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      {:ok, item} =
        Item
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "item-source-123",
          name: "Test Product",
          item_type: :service,
          is_sold: true,
          revenue_account_id: revenue_account.id,
          expense_account_id: expense_account.id
        })
        |> Ash.create(tenant: tenant.id)

      {:ok,
       tenant: tenant,
       item: item,
       revenue_account: revenue_account,
       expense_account: expense_account}
    end

    test "loads items by UUID id", %{tenant: tenant, item: item} do
      cache = AccountResolver.load_item_cache(tenant.id, [item.id])

      assert Map.has_key?(cache, item.id)
      assert cache[item.id].id == item.id
    end

    test "loads items by source_id", %{tenant: tenant, item: item} do
      cache = AccountResolver.load_item_cache(tenant.id, ["item-source-123"])

      assert Map.has_key?(cache, "item-source-123")
      assert cache["item-source-123"].id == item.id
    end

    test "loads mixed UUIDs and source_ids", %{tenant: tenant, item: item} do
      cache = AccountResolver.load_item_cache(tenant.id, [item.id, "item-source-123"])

      # Both lookups should resolve to the same item
      assert cache[item.id].id == item.id
      assert cache["item-source-123"].id == item.id
    end

    test "returns empty map for empty product_ids", %{tenant: tenant} do
      assert AccountResolver.load_item_cache(tenant.id, []) == %{}
    end

    test "filters out nil product_ids", %{tenant: tenant, item: item} do
      cache = AccountResolver.load_item_cache(tenant.id, [nil, item.id, nil])

      assert Map.has_key?(cache, item.id)
      assert map_size(cache) == 1
    end

    test "returns empty map for unknown product_ids", %{tenant: tenant} do
      unknown_uuid = Ecto.UUID.generate()
      cache = AccountResolver.load_item_cache(tenant.id, [unknown_uuid])

      assert cache == %{}
    end
  end

  describe "collect_product_ids/1" do
    test "extracts product_id from lines" do
      lines = [
        %{"product_id" => "prod-1", "amount" => "100"},
        %{"product_id" => "prod-2", "amount" => "200"},
        %{"amount" => "50"}
      ]

      assert AccountResolver.collect_product_ids(lines) == ["prod-1", "prod-2"]
    end

    test "extracts item_id when product_id is missing" do
      lines = [
        %{"item_id" => "item-1", "amount" => "100"},
        %{"product_id" => "prod-1", "amount" => "200"}
      ]

      ids = AccountResolver.collect_product_ids(lines)
      assert "item-1" in ids
      assert "prod-1" in ids
    end

    test "deduplicates ids" do
      lines = [
        %{"product_id" => "prod-1"},
        %{"product_id" => "prod-1"}
      ]

      assert AccountResolver.collect_product_ids(lines) == ["prod-1"]
    end

    test "handles atom keys" do
      lines = [
        %{product_id: "prod-1"},
        %{item_id: "item-1"}
      ]

      ids = AccountResolver.collect_product_ids(lines)
      assert "prod-1" in ids
      assert "item-1" in ids
    end
  end
end
