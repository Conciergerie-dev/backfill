# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.VendorPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.Vendor
  alias Backfill.AccountsFixtures

  describe "Vendor policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test vendor
      {:ok, vendor} =
        Vendor
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "vnd-#{System.unique_integer()}",
          name: "Test Vendor"
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        vendor: vendor
      }
    end

    test "admin can read vendors", %{tenant: tenant, admin_actor: actor, vendor: vendor} do
      assert {:ok, result} =
               Vendor
               |> Ash.Query.filter(id == ^vendor.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == vendor.id
    end

    test "member can read vendors", %{tenant: tenant, member_actor: actor, vendor: vendor} do
      assert {:ok, result} =
               Vendor
               |> Ash.Query.filter(id == ^vendor.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == vendor.id
    end

    test "admin can update vendors", %{tenant: tenant, admin_actor: actor, vendor: vendor} do
      assert {:ok, updated} =
               vendor
               |> Ash.Changeset.for_update(:update, %{email: "vendor@test.com"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.email == "vendor@test.com"
    end

    test "member can update vendors (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      vendor: vendor
    } do
      assert {:ok, updated} =
               vendor
               |> Ash.Changeset.for_update(:update, %{phone: "555-0200"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.phone == "555-0200"
    end

    test "system admin bypasses all policies", %{tenant: tenant, vendor: vendor} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               Vendor
               |> Ash.Query.filter(id == ^vendor.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end

    test "nil actor cannot read vendors", %{tenant: tenant, vendor: vendor} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Vendor
               |> Ash.Query.filter(id == ^vendor.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read vendors", %{tenant: tenant, vendor: vendor} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Vendor
               |> Ash.Query.filter(id == ^vendor.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
