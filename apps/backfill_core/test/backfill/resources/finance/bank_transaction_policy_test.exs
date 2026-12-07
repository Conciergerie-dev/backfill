# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.BankTransactionPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.AccountsFixtures

  describe "BankTransaction policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a bank account first (FK requirement)
      {:ok, bank_account} =
        BankAccount
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "ba-#{System.unique_integer()}",
          institution_name: "Test Bank",
          name: "Test Checking",
          account_type: "checking",
          currency: "USD"
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      # Create a test bank transaction
      {:ok, txn} =
        BankTransaction
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          bank_account_id: bank_account.id,
          source_system: "test",
          source_id: "txn-#{System.unique_integer()}",
          amount: Decimal.new("50.00"),
          currency: "USD",
          posted_at: DateTime.utc_now(),
          description: "Test transaction"
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        txn: txn
      }
    end

    test "admin can read bank transactions", %{tenant: tenant, admin_actor: actor, txn: txn} do
      assert {:ok, result} =
               BankTransaction
               |> Ash.Query.filter(id == ^txn.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == txn.id
    end

    test "member can read bank transactions", %{tenant: tenant, member_actor: actor, txn: txn} do
      assert {:ok, result} =
               BankTransaction
               |> Ash.Query.filter(id == ^txn.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == txn.id
    end

    test "admin can update bank transactions", %{tenant: tenant, admin_actor: actor, txn: txn} do
      assert {:ok, updated} =
               txn
               |> Ash.Changeset.for_update(:update, %{category: "office_supplies"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.category == "office_supplies"
    end

    test "member can update bank transactions (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      txn: txn
    } do
      assert {:ok, updated} =
               txn
               |> Ash.Changeset.for_update(:update, %{category: "travel"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.category == "travel"
    end

    test "system admin bypasses all policies", %{tenant: tenant, txn: txn} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               BankTransaction
               |> Ash.Query.filter(id == ^txn.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end

    test "nil actor cannot read bank transactions", %{tenant: tenant, txn: txn} do
      assert {:error, %Ash.Error.Forbidden{}} =
               BankTransaction
               |> Ash.Query.filter(id == ^txn.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read bank transactions", %{tenant: tenant, txn: txn} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               BankTransaction
               |> Ash.Query.filter(id == ^txn.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
