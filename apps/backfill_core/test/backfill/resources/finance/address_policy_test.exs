# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.AddressPolicyTest do
  @moduledoc """
  Policy tests for Address resource authorization.
  """
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.Address
  alias Backfill.AccountsFixtures

  describe "Address policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a customer to own the address
      {:ok, customer} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust-policy-#{System.unique_integer([:positive])}",
              "name" => "Policy Test Customer"
            }
          },
          tenant: tenant.id
        )

      # Create a test address
      {:ok, address} =
        Finance.create_address(
          %{
            tenant_id: tenant.id,
            addressable_type: "customer",
            addressable_id: customer.id,
            line1: "123 Policy St",
            city: "Boston",
            state: "MA",
            source_system: "test",
            source_id: "addr-policy-#{System.unique_integer([:positive])}"
          },
          authorize?: false,
          tenant: tenant.id
        )

      %{
        tenant: tenant,
        customer: customer,
        admin_actor: admin_actor,
        member_actor: member_actor,
        address: address
      }
    end

    test "admin can read addresses", %{tenant: tenant, admin_actor: actor, address: address} do
      assert {:ok, result} =
               Address
               |> Ash.Query.filter(id == ^address.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == address.id
    end

    test "member can read addresses (has finance:read)", %{
      tenant: tenant,
      member_actor: actor,
      address: address
    } do
      assert {:ok, result} =
               Address
               |> Ash.Query.filter(id == ^address.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == address.id
    end

    test "admin can create addresses", %{tenant: tenant, admin_actor: actor, customer: customer} do
      assert {:ok, addr} =
               Address
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 addressable_type: "customer",
                 addressable_id: customer.id,
                 line1: "Admin Created St",
                 source_system: "test",
                 source_id: "admin-create-#{System.unique_integer([:positive])}"
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert addr.line1 == "Admin Created St"
    end

    test "member can create addresses (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      customer: customer
    } do
      assert {:ok, addr} =
               Address
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 addressable_type: "customer",
                 addressable_id: customer.id,
                 line1: "Member Created St",
                 source_system: "test",
                 source_id: "member-create-#{System.unique_integer([:positive])}"
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert addr.line1 == "Member Created St"
    end

    test "admin can update addresses", %{tenant: tenant, admin_actor: actor, address: address} do
      assert {:ok, updated} =
               address
               |> Ash.Changeset.for_update(:update, %{city: "Cambridge"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.city == "Cambridge"
    end

    test "member can update addresses (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      address: address
    } do
      assert {:ok, updated} =
               address
               |> Ash.Changeset.for_update(:update, %{city: "Somerville"})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.city == "Somerville"
    end

    test "admin can destroy addresses", %{tenant: tenant, admin_actor: actor, customer: customer} do
      {:ok, addr} =
        Finance.create_address(
          %{
            tenant_id: tenant.id,
            addressable_type: "customer",
            addressable_id: customer.id,
            line1: "To Delete",
            source_system: "test",
            source_id: "admin-destroy-#{System.unique_integer([:positive])}"
          },
          authorize?: false,
          tenant: tenant.id
        )

      assert :ok =
               addr
               |> Ash.Changeset.for_destroy(:destroy)
               |> Ash.destroy(actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "system admin bypasses all policies", %{tenant: tenant, address: address} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               Address
               |> Ash.Query.filter(id == ^address.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end

    test "nil actor cannot read addresses", %{tenant: tenant, address: address} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Address
               |> Ash.Query.filter(id == ^address.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read addresses", %{tenant: tenant, address: address} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Address
               |> Ash.Query.filter(id == ^address.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
