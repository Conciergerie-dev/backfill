# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.LocationPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.Location
  alias Backfill.AccountsFixtures

  describe "Location policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test location
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Test Location"})
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        location: location
      }
    end

    test "admin can read locations", %{
      tenant: tenant,
      admin_actor: actor,
      location: location
    } do
      assert {:ok, result} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == location.id
    end

    test "member can read locations", %{
      tenant: tenant,
      member_actor: actor,
      location: location
    } do
      assert {:ok, result} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == location.id
    end

    test "admin can create location", %{tenant: tenant, admin_actor: actor} do
      assert {:ok, created} =
               Location
               |> Ash.Changeset.for_create(:create, %{name: "Admin Location"})
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert created.name == "Admin Location"
    end

    test "member can create location (has finance:write)", %{
      tenant: tenant,
      member_actor: actor
    } do
      assert {:ok, created} =
               Location
               |> Ash.Changeset.for_create(:create, %{name: "Member Location"})
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert created.name == "Member Location"
    end

    test "admin can update location", %{
      tenant: tenant,
      admin_actor: actor,
      location: location
    } do
      assert {:ok, updated} =
               location
               |> Ash.Changeset.for_update(:update, %{name: "Updated Location"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Updated Location"
    end

    test "member can update location (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      location: location
    } do
      assert {:ok, updated} =
               location
               |> Ash.Changeset.for_update(:update, %{name: "Member Updated"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Member Updated"
    end

    test "admin can destroy location", %{tenant: tenant, admin_actor: actor} do
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "To Delete"})
        |> Ash.create(authorize?: false, tenant: tenant.id)

      assert :ok = Ash.destroy(location, actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "system admin bypasses all policies", %{tenant: tenant, location: location} do
      system_actor = Actor.system()

      assert {:ok, result} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)

      assert result.id == location.id
    end

    test "nil actor cannot read locations", %{tenant: tenant, location: location} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read locations", %{tenant: tenant, location: location} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end

    test "cross-tenant isolation", %{location: location} do
      # Create a second tenant
      {other_user, other_tenant, other_tenant_user, _} =
        AccountsFixtures.admin_fixture(%{email: "other@test.com", tenant_name: "Other Tenant"})

      other_actor = Actor.new(other_user, other_tenant, other_tenant_user)

      # Other tenant's admin cannot see the first tenant's location
      assert {:ok, nil} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read_one(actor: other_actor, authorize?: true, tenant: other_tenant.id)
    end
  end
end
