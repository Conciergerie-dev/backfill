# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantUser do
  @moduledoc """
  Ash resource for user-tenant memberships.

  Users belong to companies through native memberships, each with its own role.
  Pending invitations are matched to users by their verified email address.

  Roles are `:admin`, `:accountant`, `:member`, and `:viewer`.
  Optional legacy Stytch identifiers and their uniqueness constraints are retained
  for existing installations; native invitation acceptance does not update them.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("tenant_users")
    repo(Backfill.Repo)

    identity_wheres_to_sql(
      stytch_member: "stytch_member_id IS NOT NULL",
      unique_user_tenant: "user_id IS NOT NULL",
      pending_invite: "invite_status = 'pending'"
    )
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
    global?(true)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :user_id, :uuid do
      # Allow nil for pending invites (user hasn't accepted yet)
      allow_nil?(true)
    end

    attribute :tenant_id, :uuid do
      allow_nil?(false)
    end

    attribute :stytch_member_id, :string do
      allow_nil?(true)
    end

    attribute :role, :atom do
      constraints(one_of: [:admin, :member, :accountant, :viewer])
      default(:member)
      allow_nil?(false)
    end

    attribute :invite_status, :atom do
      constraints(one_of: [:pending, :accepted])
      default(:accepted)
      allow_nil?(false)
    end

    attribute :invited_email, :string do
      # Store the invited email for pending invites
      allow_nil?(true)
    end

    attribute :invited_by_user_id, :uuid do
      allow_nil?(true)
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_user_tenant, [:user_id, :tenant_id], where: expr(not is_nil(user_id)))
    identity(:stytch_member, [:stytch_member_id], where: expr(not is_nil(stytch_member_id)))

    identity(:pending_invite, [:tenant_id, :invited_email],
      where: expr(invite_status == :pending)
    )
  end

  relationships do
    # Note: user_id is a plain attribute since User is an Ecto schema, not an Ash resource.
    # The relationship is handled at the Ecto level in User.has_many(:tenant_users, ...)

    belongs_to :tenant, Backfill.Resources.Tenant do
      attribute_type(:uuid)
      source_attribute(:tenant_id)
      allow_nil?(false)
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :user_id,
        :tenant_id,
        :stytch_member_id,
        :role,
        :invite_status,
        :invited_email,
        :invited_by_user_id
      ])
    end

    create :create_invite do
      description("Create a pending invite for a new team member")
      accept([:tenant_id, :role, :invited_email, :invited_by_user_id])
      change(set_attribute(:invite_status, :pending))
    end

    update :update do
      primary?(true)
      accept([:role])
    end

    update :accept_invite do
      description("Accept a pending invitation and link to user account")
      require_atomic?(false)

      argument(:user_id, :uuid, allow_nil?: false)
      change(set_attribute(:invite_status, :accepted))
      change(set_attribute(:user_id, arg(:user_id)))
    end

    read :by_user_and_tenant do
      argument(:user_id, :uuid, allow_nil?: false)
      argument(:tenant_id, :uuid, allow_nil?: false)
      filter(expr(user_id == ^arg(:user_id) and tenant_id == ^arg(:tenant_id)))
    end

    read :for_user do
      argument(:user_id, :uuid, allow_nil?: false)
      filter(expr(user_id == ^arg(:user_id)))
    end

    read :for_tenant do
      argument(:tenant_id, :uuid, allow_nil?: false)
      filter(expr(tenant_id == ^arg(:tenant_id)))
    end

    read :pending_for_email do
      argument(:email, :string, allow_nil?: false)
      filter(expr(invited_email == ^arg(:email) and invite_status == :pending))
    end
  end
end
