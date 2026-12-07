# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.AccountTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Account
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "create_canonical_account/2" do
    test "creates an account with valid attributes", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-001",
        name: "Test Account",
        code: "9000",
        type: "asset",
        subsidiary_id: "sub-main",
        active: true
      }

      {:ok, account} = Ledger.create_canonical_account(attrs, tenant: tenant.id)

      assert account.name == "Test Account"
      assert account.code == "9000"
      assert account.type == "asset"
      assert account.subsidiary_id == "sub-main"
      assert account.source_system == "manual"
      assert account.active == true
    end

    test "auto-generates code if not provided", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-no-code",
        name: "Account Without Code",
        type: "expense"
      }

      {:ok, account} = Ledger.create_canonical_account(attrs, tenant: tenant.id)

      # Code should be auto-generated (not nil)
      assert not is_nil(account.code)
    end

    test "requires source_system", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_id: "test-002",
        name: "Missing Source System",
        code: "9001"
      }

      assert {:error, _} = Ledger.create_canonical_account(attrs, tenant: tenant.id)
    end

    test "requires source_id", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        name: "Missing Source ID",
        code: "9002"
      }

      assert {:error, _} = Ledger.create_canonical_account(attrs, tenant: tenant.id)
    end

    test "requires name", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "test-003",
        code: "9003"
      }

      assert {:error, _} = Ledger.create_canonical_account(attrs, tenant: tenant.id)
    end
  end

  describe "slot assignment" do
    test "persists account slot from ingest", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "foundation-fields-001",
        name: "Operating Cash",
        code: "1010",
        type: "asset",
        slot: "cash"
      }

      {:ok, account} = Ledger.create_canonical_account(attrs, tenant: tenant.id)

      assert account.slot == "cash"
    end

    test "creates account with slot", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "slot-test-001",
        name: "Cash Account",
        code: "1000",
        type: "asset",
        slot: "cash"
      }

      {:ok, account} = Ledger.create_canonical_account(attrs, tenant: tenant.id)

      assert account.slot == "cash"
    end

    test "rejects invalid slot value", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "slot-test-002",
        name: "Invalid Slot Account",
        code: "1001",
        type: "asset",
        slot: "invalid_slot_name"
      }

      assert {:error, _} = Ledger.create_canonical_account(attrs, tenant: tenant.id)
    end

    test "enforces unique slot per tenant", %{tenant: tenant} do
      # Create first account with slot
      attrs1 = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "slot-unique-001",
        name: "First Cash Account",
        code: "1000",
        type: "asset",
        slot: "cash"
      }

      {:ok, _} = Ledger.create_canonical_account(attrs1, tenant: tenant.id)

      # Try to create second account with same slot
      attrs2 = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "slot-unique-002",
        name: "Second Cash Account",
        code: "1001",
        type: "asset",
        slot: "cash"
      }

      assert {:error, _} = Ledger.create_canonical_account(attrs2, tenant: tenant.id)
    end

    test "allows same slot for different tenants" do
      tenant1 = TenantsFixtures.tenant_fixture()
      tenant2 = TenantsFixtures.tenant_fixture()

      attrs1 = %{
        tenant_id: tenant1.id,
        source_system: "manual",
        source_id: "multi-tenant-001",
        name: "Tenant 1 Cash",
        code: "1000",
        type: "asset",
        slot: "cash"
      }

      attrs2 = %{
        tenant_id: tenant2.id,
        source_system: "manual",
        source_id: "multi-tenant-002",
        name: "Tenant 2 Cash",
        code: "1000",
        type: "asset",
        slot: "cash"
      }

      {:ok, account1} = Ledger.create_canonical_account(attrs1, tenant: tenant1.id)
      {:ok, account2} = Ledger.create_canonical_account(attrs2, tenant: tenant2.id)

      assert account1.slot == "cash"
      assert account2.slot == "cash"
      assert account1.tenant_id != account2.tenant_id
    end
  end

  describe "read actions" do
    setup %{tenant: tenant} do
      # Create some test accounts
      accounts =
        for {code, name, type, source} <- [
              {"1000", "Cash", "asset", "manual"},
              {"1100", "Accounts Receivable", "asset", "quickbooks"},
              {"2000", "Accounts Payable", "liability", "quickbooks"},
              {"4000", "Revenue", "revenue", "manual"},
              {"5000", "Expense", "expense", "manual"}
            ] do
          {:ok, acc} =
            Ledger.create_canonical_account(
              %{
                tenant_id: tenant.id,
                source_system: source,
                source_id: code,
                name: name,
                code: code,
                type: type,
                active: true
              },
              tenant: tenant.id
            )

          acc
        end

      {:ok, accounts: accounts}
    end

    test "list_canonical_accounts/1 returns all accounts", %{tenant: tenant, accounts: accounts} do
      {:ok, found} = Ledger.list_canonical_accounts(tenant: tenant.id)

      assert length(found) >= length(accounts)
    end

    test "list_accounts_by_source/2 filters by source system", %{tenant: tenant} do
      {:ok, qb_accounts} = Ledger.list_accounts_by_source("quickbooks", tenant: tenant.id)

      assert length(qb_accounts) == 2
      assert Enum.all?(qb_accounts, &(&1.source_system == "quickbooks"))
    end

    test "list_accounts_by_type/2 filters by account type", %{tenant: tenant} do
      {:ok, assets} = Ledger.list_accounts_by_type("asset", tenant: tenant.id)

      assert length(assets) == 2
      assert Enum.all?(assets, &(&1.type == "asset"))
    end

    test "get_canonical_account/2 returns account by ID", %{tenant: tenant, accounts: accounts} do
      account = List.first(accounts)

      {:ok, found} = Ledger.get_canonical_account(account.id, tenant: tenant.id)

      assert found.id == account.id
      assert found.name == account.name
    end
  end

  describe "hierarchical accounts" do
    test "creates child account with parent reference", %{tenant: tenant} do
      # Create parent account
      {:ok, parent} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "travel",
            name: "Travel",
            code: "6000",
            type: "expense"
          },
          tenant: tenant.id
        )

      # Create child account
      {:ok, child} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "travel-airfare",
            name: "Travel:Airfare",
            code: "6010",
            type: "expense",
            parent_account_id: parent.id
          },
          tenant: tenant.id
        )

      assert child.parent_account_id == parent.id
    end

    test "leaf_name/1 extracts last segment of hierarchical name" do
      assert Account.leaf_name("Travel:Airfare") == "Airfare"
      assert Account.leaf_name("Owner's Draws:401k Contributions") == "401k Contributions"
      assert Account.leaf_name("Cash") == "Cash"
      assert Account.leaf_name(nil) == nil
    end

    test "parent_name/1 extracts parent path" do
      assert Account.parent_name("Travel:Airfare") == "Travel"
      assert Account.parent_name("Personal expenses:Federal taxes") == "Personal expenses"
      assert Account.parent_name("Cash") == nil
      assert Account.parent_name(nil) == nil
    end
  end

  describe "sub_type validation" do
    test "valid_sub_type?/2 returns true for valid combinations" do
      assert Account.valid_sub_type?("asset", "bank") == true
      assert Account.valid_sub_type?("asset", "accounts_receivable") == true
      assert Account.valid_sub_type?("liability", "accounts_payable") == true
      assert Account.valid_sub_type?("expense", "cogs") == true
    end

    test "valid_sub_type?/2 returns false for invalid combinations" do
      assert Account.valid_sub_type?("asset", "cogs") == false
      assert Account.valid_sub_type?("liability", "bank") == false
    end

    test "valid_sub_type?/2 allows nil sub_type" do
      assert Account.valid_sub_type?("asset", nil) == true
    end
  end

  describe "code uniqueness" do
    test "enforces unique code within tenant", %{tenant: tenant} do
      attrs1 = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "dup-code-001",
        name: "First Account",
        code: "7777",
        type: "asset"
      }

      attrs2 = %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "dup-code-002",
        name: "Second Account",
        code: "7777",
        type: "liability"
      }

      {:ok, _} = Ledger.create_canonical_account(attrs1, tenant: tenant.id)

      # Second account with same code should fail
      assert {:error, _} = Ledger.create_canonical_account(attrs2, tenant: tenant.id)
    end

    test "allows same code for different tenants" do
      tenant1 = TenantsFixtures.tenant_fixture()
      tenant2 = TenantsFixtures.tenant_fixture()

      attrs1 = %{
        tenant_id: tenant1.id,
        source_system: "manual",
        source_id: "same-code-001",
        name: "Tenant 1 Account",
        code: "8888",
        type: "asset"
      }

      attrs2 = %{
        tenant_id: tenant2.id,
        source_system: "manual",
        source_id: "same-code-002",
        name: "Tenant 2 Account",
        code: "8888",
        type: "asset"
      }

      {:ok, account1} = Ledger.create_canonical_account(attrs1, tenant: tenant1.id)
      {:ok, account2} = Ledger.create_canonical_account(attrs2, tenant: tenant2.id)

      assert account1.code == "8888"
      assert account2.code == "8888"
      assert account1.tenant_id != account2.tenant_id
    end
  end

  describe "valid_* functions" do
    test "valid_slots/0 returns all valid slots" do
      slots = Account.valid_slots()

      assert "cash" in slots
      assert "ar" in slots
      assert "ap" in slots
      assert "revenue" in slots
      assert "shipping_income" in slots
      assert "shipping_cost" in slots
      assert "stripe_clearing" in slots
      assert "realized_fx_gain" in slots
      assert "realized_fx_loss" in slots
      assert "unrealized_fx_gain" in slots
      assert "unrealized_fx_loss" in slots
    end

    test "valid_source_systems/0 returns valid source systems" do
      systems = Account.valid_source_systems()

      assert "manual" in systems
      assert "quickbooks" in systems
      assert "template" in systems
    end

    test "valid_account_types/0 returns valid account types" do
      types = Account.valid_account_types()

      assert "asset" in types
      assert "liability" in types
      assert "equity" in types
      assert "revenue" in types
      assert "expense" in types
    end

    test "valid_sub_types_for_type/1 returns valid sub_types for each type" do
      assert "bank" in Account.valid_sub_types_for_type("asset")
      assert "accounts_payable" in Account.valid_sub_types_for_type("liability")
      assert "retained_earnings" in Account.valid_sub_types_for_type("equity")
      assert "income" in Account.valid_sub_types_for_type("revenue")
      assert "cogs" in Account.valid_sub_types_for_type("expense")
    end
  end
end
