# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ConnectorPermissionsTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.TenantConnection
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.AccountsFixtures

  describe "TenantConnection policies (connectors:read/write)" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test connection
      {:ok, connection} =
        TenantConnection
        |> Ash.Changeset.for_create(:create, %{
          connector: "stripe",
          connection_id: "conn_#{System.unique_integer([:positive])}",
          label: "Test Stripe"
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        connection: connection
      }
    end

    test "admin can read connections", %{
      tenant: tenant,
      admin_actor: actor,
      connection: connection
    } do
      assert {:ok, result} =
               TenantConnection
               |> Ash.Query.filter(id == ^connection.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == connection.id
    end

    test "member can read connections (has connectors:read)", %{
      tenant: tenant,
      member_actor: actor,
      connection: connection
    } do
      assert {:ok, result} =
               TenantConnection
               |> Ash.Query.filter(id == ^connection.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == connection.id
    end

    test "admin can update connections", %{
      tenant: tenant,
      admin_actor: actor,
      connection: connection
    } do
      assert {:ok, updated} =
               connection
               |> Ash.Changeset.for_update(:update, %{label: "Updated Stripe"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.label == "Updated Stripe"
    end

    test "member cannot update connections (no connectors:write)", %{
      tenant: tenant,
      member_actor: actor,
      connection: connection
    } do
      assert {:error, %Ash.Error.Forbidden{}} =
               connection
               |> Ash.Changeset.for_update(:update, %{label: "Hacked"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "member cannot create connections", %{tenant: tenant, member_actor: actor} do
      assert {:error, %Ash.Error.Forbidden{}} =
               TenantConnection
               |> Ash.Changeset.for_create(:create, %{
                 connector: "quickbooks",
                 connection_id: "conn_new",
                 label: "New Connection"
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "member cannot destroy connections", %{
      tenant: tenant,
      member_actor: actor,
      connection: connection
    } do
      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.destroy(connection, actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "system admin bypasses all policies", %{tenant: tenant, connection: connection} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               TenantConnection
               |> Ash.Query.filter(id == ^connection.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end
  end

  describe "BankAccount policies (banking:read/write)" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member2@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test bank account
      {:ok, bank_account} =
        BankAccount
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "ba_#{System.unique_integer([:positive])}",
          institution_name: "Test Bank",
          name: "Checking Account",
          account_type: "checking",
          currency: "USD"
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        bank_account: bank_account
      }
    end

    test "admin can read bank accounts", %{
      tenant: tenant,
      admin_actor: actor,
      bank_account: bank_account
    } do
      assert {:ok, result} =
               BankAccount
               |> Ash.Query.filter(id == ^bank_account.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == bank_account.id
    end

    test "member can read bank accounts (has banking:read)", %{
      tenant: tenant,
      member_actor: actor,
      bank_account: bank_account
    } do
      assert {:ok, result} =
               BankAccount
               |> Ash.Query.filter(id == ^bank_account.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == bank_account.id
    end

    test "admin can update bank accounts", %{
      tenant: tenant,
      admin_actor: actor,
      bank_account: bank_account
    } do
      assert {:ok, updated} =
               bank_account
               |> Ash.Changeset.for_update(:update, %{name: "Savings Account"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Savings Account"
    end

    test "member can update bank accounts (has banking:write)", %{
      tenant: tenant,
      member_actor: actor,
      bank_account: bank_account
    } do
      assert {:ok, updated} =
               bank_account
               |> Ash.Changeset.for_update(:update, %{name: "Savings Account"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Savings Account"
    end

    test "member can create bank accounts", %{tenant: tenant, member_actor: actor} do
      assert {:ok, created} =
               BankAccount
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 source_system: "manual",
                 source_id: "ba_new",
                 institution_name: "New Bank",
                 name: "New Account",
                 account_type: "checking",
                 currency: "USD"
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert created.name == "New Account"
    end

    test "member can destroy bank accounts", %{
      tenant: tenant,
      member_actor: actor,
      bank_account: bank_account
    } do
      assert :ok =
               Ash.destroy(bank_account, actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "system admin bypasses all policies", %{tenant: tenant, bank_account: bank_account} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               BankAccount
               |> Ash.Query.filter(id == ^bank_account.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
