# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ClassPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.Class
  alias Backfill.AccountsFixtures

  describe "Class policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test class
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Test Class"})
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        class: class
      }
    end

    test "admin can read classes", %{tenant: tenant, admin_actor: actor, class: class} do
      assert {:ok, result} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == class.id
    end

    test "member can read classes", %{tenant: tenant, member_actor: actor, class: class} do
      assert {:ok, result} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == class.id
    end

    test "admin can create class", %{tenant: tenant, admin_actor: actor} do
      assert {:ok, created} =
               Class
               |> Ash.Changeset.for_create(:create, %{name: "Admin Class"})
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert created.name == "Admin Class"
    end

    test "member can create class (has finance:write)", %{tenant: tenant, member_actor: actor} do
      assert {:ok, created} =
               Class
               |> Ash.Changeset.for_create(:create, %{name: "Member Class"})
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert created.name == "Member Class"
    end

    test "admin can update class", %{tenant: tenant, admin_actor: actor, class: class} do
      assert {:ok, updated} =
               class
               |> Ash.Changeset.for_update(:update, %{name: "Updated Class"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Updated Class"
    end

    test "member can update class (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      class: class
    } do
      assert {:ok, updated} =
               class
               |> Ash.Changeset.for_update(:update, %{name: "Member Updated"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.name == "Member Updated"
    end

    test "admin can destroy class", %{tenant: tenant, admin_actor: actor} do
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "To Delete"})
        |> Ash.create(authorize?: false, tenant: tenant.id)

      assert :ok = Ash.destroy(class, actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "system admin bypasses all policies", %{tenant: tenant, class: class} do
      system_actor = Actor.system()

      assert {:ok, result} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)

      assert result.id == class.id
    end

    test "nil actor cannot read classes", %{tenant: tenant, class: class} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read classes", %{tenant: tenant, class: class} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end

    test "cross-tenant isolation", %{class: class} do
      # Create a second tenant
      {other_user, other_tenant, other_tenant_user, _} =
        AccountsFixtures.admin_fixture(%{email: "other@test.com", tenant_name: "Other Tenant"})

      other_actor = Actor.new(other_user, other_tenant, other_tenant_user)

      # Other tenant's admin cannot see the first tenant's class
      assert {:ok, nil} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read_one(actor: other_actor, authorize?: true, tenant: other_tenant.id)
    end
  end
end
