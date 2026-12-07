# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantUserActionsTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Accounts
  alias Backfill.Domains.Platform
  alias Backfill.Resources.TenantUser

  import Backfill.AccountsFixtures

  setup do
    {admin_user, tenant, admin_tu} = user_with_tenant_fixture()

    %{tenant: tenant, admin_user: admin_user, admin_tu: admin_tu}
  end

  describe "create_invite action" do
    test "creates a pending tenant_user with no user_id", %{tenant: tenant} do
      email = "invite-#{System.unique_integer()}@test.com"

      assert {:ok, tu} =
               TenantUser
               |> Ash.Changeset.for_create(:create_invite, %{
                 tenant_id: tenant.id,
                 role: :member,
                 invited_email: email
               })
               |> Ash.create(tenant: tenant.id)

      assert tu.invite_status == :pending
      assert tu.invited_email == email
      assert tu.role == :member
      assert is_nil(tu.stytch_member_id)
      assert is_nil(tu.user_id)
    end

    test "can create admin invite", %{tenant: tenant} do
      assert {:ok, tu} =
               TenantUser
               |> Ash.Changeset.for_create(:create_invite, %{
                 tenant_id: tenant.id,
                 role: :admin,
                 invited_email: "admin-inv-#{System.unique_integer()}@test.com"
               })
               |> Ash.create(tenant: tenant.id)

      assert tu.role == :admin
      assert tu.invite_status == :pending
    end

    test "can create accountant and viewer invites", %{tenant: tenant} do
      for role <- [:accountant, :viewer] do
        assert {:ok, tu} =
                 TenantUser
                 |> Ash.Changeset.for_create(:create_invite, %{
                   tenant_id: tenant.id,
                   role: role,
                   invited_email: "#{role}-inv-#{System.unique_integer()}@test.com"
                 })
                 |> Ash.create(tenant: tenant.id)

        assert tu.role == role
        assert tu.invite_status == :pending
      end
    end

    test "rejects unknown roles", %{tenant: tenant} do
      assert {:error, _} =
               TenantUser
               |> Ash.Changeset.for_create(:create_invite, %{
                 tenant_id: tenant.id,
                 role: :owner,
                 invited_email: "owner-inv-#{System.unique_integer()}@test.com"
               })
               |> Ash.create(tenant: tenant.id)
    end

    test "enforces pending_invite identity (no duplicate pending invites)", %{tenant: tenant} do
      email = "dupe-#{System.unique_integer()}@test.com"

      {:ok, _} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :member,
          invited_email: email
        })
        |> Ash.create(tenant: tenant.id)

      assert {:error, _} =
               TenantUser
               |> Ash.Changeset.for_create(:create_invite, %{
                 tenant_id: tenant.id,
                 role: :member,
                 invited_email: email
               })
               |> Ash.create(tenant: tenant.id)
    end
  end

  describe "accept_invite action" do
    test "preserves an existing legacy identifier", %{tenant: tenant} do
      user = user_fixture()
      legacy_id = "legacy-member-#{System.unique_integer([:positive])}"

      membership =
        Platform.create_tenant_user!(
          %{
            tenant_id: tenant.id,
            role: :member,
            invited_email: user.email,
            invite_status: :pending,
            stytch_member_id: legacy_id
          },
          tenant: tenant.id
        )

      accepted = Accounts.accept_verified_invitation(membership, user)

      assert accepted.user_id == user.id
      assert accepted.stytch_member_id == legacy_id
    end

    test "links user and sets status to accepted", %{tenant: tenant} do
      email = "accept-#{System.unique_integer()}@test.com"

      {:ok, pending_tu} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :member,
          invited_email: email
        })
        |> Ash.create(tenant: tenant.id)

      # Create a user to link
      {:ok, user} =
        Accounts.create_user(%{email: email, name: "Acceptor"})

      assert {:ok, accepted_tu} =
               pending_tu
               |> Ash.Changeset.for_update(:accept_invite, %{
                 user_id: user.id
               })
               |> Ash.update(tenant: tenant.id)

      assert accepted_tu.invite_status == :accepted
      assert accepted_tu.user_id == user.id
      assert is_nil(accepted_tu.stytch_member_id)
    end

    test "preserves the original role after acceptance", %{tenant: tenant} do
      email = "role-#{System.unique_integer()}@test.com"

      {:ok, pending_tu} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :admin,
          invited_email: email
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, user} = Accounts.create_user(%{email: email})

      {:ok, accepted} =
        pending_tu
        |> Ash.Changeset.for_update(:accept_invite, %{user_id: user.id})
        |> Ash.update(tenant: tenant.id)

      assert accepted.role == :admin
    end

    test "preserves accountant and viewer roles after acceptance", %{tenant: tenant} do
      for role <- [:accountant, :viewer] do
        email = "#{role}-accept-#{System.unique_integer()}@test.com"

        {:ok, pending_tu} =
          TenantUser
          |> Ash.Changeset.for_create(:create_invite, %{
            tenant_id: tenant.id,
            role: role,
            invited_email: email
          })
          |> Ash.create(tenant: tenant.id)

        {:ok, user} = Accounts.create_user(%{email: email})

        {:ok, accepted} =
          pending_tu
          |> Ash.Changeset.for_update(:accept_invite, %{user_id: user.id})
          |> Ash.update(tenant: tenant.id)

        assert accepted.role == role
      end
    end
  end

  describe "update action" do
    test "can update tenant_user to accountant and viewer", %{tenant: tenant} do
      {_member_user, member_tu} = add_user_to_tenant(tenant, role: :member)

      assert {:ok, accountant} =
               member_tu
               |> Ash.Changeset.for_update(:update, %{role: :accountant})
               |> Ash.update(tenant: tenant.id)

      assert accountant.role == :accountant

      assert {:ok, viewer} =
               accountant
               |> Ash.Changeset.for_update(:update, %{role: :viewer})
               |> Ash.update(tenant: tenant.id)

      assert viewer.role == :viewer
    end
  end

  describe "for_tenant read action" do
    test "returns all tenant_users for a tenant", %{tenant: tenant, admin_tu: admin_tu} do
      # Add a member
      {_member_user, member_tu} = add_user_to_tenant(tenant, role: :member)

      # Add a pending invite
      {:ok, pending_tu} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :member,
          invited_email: "pending-#{System.unique_integer()}@test.com"
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, results} =
        TenantUser
        |> Ash.Query.for_read(:for_tenant, %{tenant_id: tenant.id})
        |> Ash.read(tenant: tenant.id)

      result_ids = Enum.map(results, & &1.id) |> MapSet.new()

      assert MapSet.member?(result_ids, admin_tu.id)
      assert MapSet.member?(result_ids, member_tu.id)
      assert MapSet.member?(result_ids, pending_tu.id)
    end
  end

  describe "pending_for_email read action" do
    test "finds pending invites by email", %{tenant: tenant} do
      email = "findme-#{System.unique_integer()}@test.com"

      {:ok, pending_tu} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :member,
          invited_email: email
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, results} =
        TenantUser
        |> Ash.Query.for_read(:pending_for_email, %{email: email})
        |> Ash.read(tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).id == pending_tu.id
    end

    test "does not return accepted invites", %{tenant: tenant} do
      email = "accepted-#{System.unique_integer()}@test.com"

      {:ok, pending_tu} =
        TenantUser
        |> Ash.Changeset.for_create(:create_invite, %{
          tenant_id: tenant.id,
          role: :member,
          invited_email: email
        })
        |> Ash.create(tenant: tenant.id)

      # Accept the invite
      {:ok, user} = Accounts.create_user(%{email: email})

      {:ok, _} =
        pending_tu
        |> Ash.Changeset.for_update(:accept_invite, %{user_id: user.id})
        |> Ash.update(tenant: tenant.id)

      {:ok, results} =
        TenantUser
        |> Ash.Query.for_read(:pending_for_email, %{email: email})
        |> Ash.read(tenant: tenant.id)

      assert results == []
    end

    test "returns empty for unknown email", %{tenant: tenant} do
      {:ok, results} =
        TenantUser
        |> Ash.Query.for_read(:pending_for_email, %{email: "nobody@test.com"})
        |> Ash.read(tenant: tenant.id)

      assert results == []
    end
  end
end
