# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.CustomerPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.Customer
  alias Backfill.AccountsFixtures

  describe "Customer policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test customer
      {:ok, customer} =
        Customer
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cust-#{System.unique_integer()}",
            "name" => "Test Customer"
          }
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        customer: customer
      }
    end

    test "admin can read customers", %{tenant: tenant, admin_actor: actor, customer: customer} do
      assert {:ok, result} =
               Customer
               |> Ash.Query.filter(id == ^customer.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == customer.id
    end

    test "member can read customers", %{tenant: tenant, member_actor: actor, customer: customer} do
      assert {:ok, result} =
               Customer
               |> Ash.Query.filter(id == ^customer.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == customer.id
    end

    test "admin can update customers", %{tenant: tenant, admin_actor: actor, customer: customer} do
      assert {:ok, updated} =
               customer
               |> Ash.Changeset.for_update(:update, %{email: "updated@test.com"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.email == "updated@test.com"
    end

    test "member can update customers (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      customer: customer
    } do
      assert {:ok, updated} =
               customer
               |> Ash.Changeset.for_update(:update, %{phone: "555-0100"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.phone == "555-0100"
    end

    test "system admin bypasses all policies", %{tenant: tenant, customer: customer} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               Customer
               |> Ash.Query.filter(id == ^customer.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end

    test "nil actor cannot read customers", %{tenant: tenant, customer: customer} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Customer
               |> Ash.Query.filter(id == ^customer.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read customers", %{tenant: tenant, customer: customer} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Customer
               |> Ash.Query.filter(id == ^customer.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
