# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AccountsInviteTest do
  use Backfill.DataCase, async: false

  alias Backfill.Accounts

  import Backfill.AccountsFixtures

  describe "get_users_by_ids/1" do
    test "returns users matching the given IDs" do
      {user1, _tenant, _tu} = user_with_tenant_fixture()
      {user2, _tenant2, _tu2} = user_with_tenant_fixture()

      result = Accounts.get_users_by_ids([user1.id, user2.id])
      ids = Enum.map(result, & &1.id) |> Enum.sort()

      assert length(result) == 2
      assert ids == Enum.sort([user1.id, user2.id])
    end

    test "returns empty list for empty input" do
      assert Accounts.get_users_by_ids([]) == []
    end

    test "returns partial results when some IDs don't exist" do
      {user, _tenant, _tu} = user_with_tenant_fixture()
      fake_id = Ecto.UUID.generate()

      result = Accounts.get_users_by_ids([user.id, fake_id])

      assert length(result) == 1
      assert hd(result).id == user.id
    end
  end

  describe "role_for_new_membership (via create_user_with_tenant_user)" do
    test "first member in a tenant becomes admin" do
      {:ok, tenant} =
        Backfill.Tenants.create_tenant(%{
          name: "Empty Tenant #{System.unique_integer()}",
          business_type: :llc,
          industry: "Technology"
        })

      email = "first-#{System.unique_integer()}@test.com"

      assert {:ok, _user, tenant_user} =
               Accounts.create_user_with_tenant_user(%{
                 email: email,
                 tenant_id: tenant.id
               })

      assert tenant_user.role == :admin
    end

    test "subsequent members get member role" do
      {:ok, tenant} =
        Backfill.Tenants.create_tenant(%{
          name: "Occupied Tenant #{System.unique_integer()}",
          business_type: :llc,
          industry: "Technology"
        })

      # First member — admin
      {:ok, _user1, tu1} =
        Accounts.create_user_with_tenant_user(%{
          email: "first-#{System.unique_integer()}@test.com",
          tenant_id: tenant.id
        })

      assert tu1.role == :admin

      # Second member — should be member
      {:ok, _user2, tu2} =
        Accounts.create_user_with_tenant_user(%{
          email: "second-#{System.unique_integer()}@test.com",
          tenant_id: tenant.id
        })

      assert tu2.role == :member
    end
  end
end
