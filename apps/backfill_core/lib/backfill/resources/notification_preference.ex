# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.NotificationPreference do
  @moduledoc """
  Per-user notification email preferences.

  Missing rows mean the category default applies.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "finance:read"

  postgres do
    table("notification_preferences")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
    global?(true)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :tenant_id, :uuid do
      allow_nil?(false)
    end

    attribute :user_id, :uuid do
      allow_nil?(false)
    end

    attribute :category, :atom do
      constraints(one_of: [:operational, :digest_daily, :digest_weekly])

      allow_nil?(false)
    end

    attribute :email_enabled, :boolean do
      default(true)
      allow_nil?(false)
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_user_category, [:tenant_id, :user_id, :category])
  end

  policies do
    policy action_type([:read, :create, :update, :destroy]) do
      authorize_if({Backfill.Checks.OwnNotificationPreference, []})
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:tenant_id, :user_id, :category, :email_enabled])
    end

    update :update do
      primary?(true)
      accept([:email_enabled])
    end

    read :for_user do
      argument(:user_id, :uuid, allow_nil?: false)
      filter(expr(user_id == ^arg(:user_id)))
    end

    read :by_user_and_category do
      argument(:user_id, :uuid, allow_nil?: false)
      argument(:category, :atom, allow_nil?: false)
      filter(expr(user_id == ^arg(:user_id) and category == ^arg(:category)))
    end
  end
end
