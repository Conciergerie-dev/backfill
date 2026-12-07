# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Backfill.Accounts` context.

  Native identities may establish passwords separately through verified recovery.
  Users belong to tenants via the `tenant_users` junction table.
  """

  alias Backfill.Accounts
  alias Backfill.Accounts.{User, Scope}
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Tenants

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"

  @doc """
  Creates a user with a confirmed account and a tenant_user membership.
  Returns a tuple of {user, tenant, tenant_user}.
  """
  def user_fixture(attrs \\ %{}) do
    tenant = ensure_tenant(attrs)

    {:ok, user} =
      %User{}
      |> User.registration_changeset(%{
        email: attrs[:email] || unique_user_email(),
        name: attrs[:name]
      })
      |> Repo.insert()

    user =
      user
      |> User.confirm_changeset()
      |> Repo.update!()

    # Create tenant_user membership
    {:ok, tenant_user} =
      Platform.create_tenant_user(
        %{
          user_id: user.id,
          tenant_id: tenant.id,
          stytch_member_id: attrs[:stytch_member_id],
          role: attrs[:role] || :admin
        },
        tenant: tenant.id
      )

    # Return user with tenant info attached for convenience
    %{user | tenant_users: [tenant_user]}
  end

  @doc """
  Creates a user with a tenant and tenant_user, returning all three.
  """
  def user_with_tenant_fixture(attrs \\ %{}) do
    tenant = ensure_tenant(attrs)
    stytch_member_id = attrs[:stytch_member_id]

    {:ok, user} =
      Accounts.create_user(%{
        email: attrs[:email] || unique_user_email(),
        name: attrs[:name]
      })

    user =
      user
      |> User.confirm_changeset()
      |> Repo.update!()

    {:ok, tenant_user} =
      Platform.create_tenant_user(
        %{
          user_id: user.id,
          tenant_id: tenant.id,
          stytch_member_id: stytch_member_id,
          role: attrs[:role] || :admin
        },
        tenant: tenant.id
      )

    {user, tenant, tenant_user}
  end

  # Ensure we have a tenant (either passed or created)
  defp ensure_tenant(%{tenant: tenant}), do: tenant

  defp ensure_tenant(%{tenant_id: tenant_id}) do
    {:ok, tenant} = Tenants.get_tenant(tenant_id)
    tenant
  end

  defp ensure_tenant(_attrs) do
    {:ok, tenant} =
      Tenants.create_tenant(%{
        name: "Test Company #{System.unique_integer()}",
        business_type: :llc,
        industry: "Technology / SaaS",
        onboarding_step: :complete
      })

    tenant
  end

  def user_scope_fixture do
    user = user_fixture()
    user_scope_fixture(user)
  end

  def user_scope_fixture(user) do
    Scope.for_user(user)
  end

  @doc """
  Creates a user with a specific role in a tenant.
  Returns {user, tenant, tenant_user, actor}.
  """
  def user_with_role_fixture(role, attrs \\ %{}) do
    {user, tenant, tenant_user} = user_with_tenant_fixture(Map.put(attrs, :role, role))

    actor = %Backfill.Actor{
      user: user,
      tenant: tenant,
      tenant_user: tenant_user,
      role: role
    }

    {user, tenant, tenant_user, actor}
  end

  @doc """
  Creates an admin user with a tenant.
  Returns {user, tenant, tenant_user, actor}.
  """
  def admin_fixture(attrs \\ %{}) do
    user_with_role_fixture(:admin, attrs)
  end

  @doc """
  Creates a member user with a tenant.
  Returns {user, tenant, tenant_user, actor}.
  """
  def member_fixture(attrs \\ %{}) do
    user_with_role_fixture(:member, attrs)
  end

  @doc """
  Adds a user to an existing tenant with a specific role.
  Returns {user, tenant_user}.
  """
  def add_user_to_tenant(tenant, opts \\ []) do
    role = Keyword.get(opts, :role, :member)
    email = Keyword.get(opts, :email, unique_user_email())

    stytch_member_id =
      Keyword.get(opts, :stytch_member_id)

    {:ok, user} =
      Accounts.create_user(%{
        email: email,
        name: opts[:name]
      })

    user =
      user
      |> Backfill.Accounts.User.confirm_changeset()
      |> Repo.update!()

    {:ok, tenant_user} =
      Platform.create_tenant_user(
        %{
          user_id: user.id,
          tenant_id: tenant.id,
          stytch_member_id: stytch_member_id,
          role: role
        },
        tenant: tenant.id
      )

    {user, tenant_user}
  end
end
