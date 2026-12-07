# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Notification do
  @moduledoc """
  Ash resource for in-app notifications.

  Notifications are tenant-scoped and target a specific user. Tenant-wide
  notifications are materialized as one row per accepted tenant user so read
  state and email delivery stay isolated per user.

  ## Types

  Type is a free-form string. Common values:
  - `"invite_sent"` - Team invite confirmation for the inviter
  - `"import_failed"` - Import job failure alert
  - `"connection_degraded"` - Connection health degraded to warning level
  - `"connection_unhealthy"` - Connection health critical failure
  - `"app_update"` - App update or announcement

  ## Severity

  - `:info` - Informational (e.g., invite sent)
  - `:warning` - Warning (e.g., connection degraded)
  - `:critical` - Critical (e.g., import failed, connection unhealthy)
  """
  use Ash.Resource,
    domain: Backfill.Domains.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write_actions: [:create, :destroy]

  postgres do
    table("notifications")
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

    attribute :type, :string do
      allow_nil?(false)
    end

    attribute :title, :string do
      allow_nil?(false)
    end

    attribute :body, :string do
      allow_nil?(false)
    end

    attribute :severity, :atom do
      constraints(one_of: [:info, :warning, :critical])
      allow_nil?(false)
    end

    attribute :read_at, :utc_datetime_usec do
      allow_nil?(true)
    end

    attribute :link, :string do
      allow_nil?(true)
    end

    attribute :metadata, :map do
      default(%{})
    end

    timestamps(type: :utc_datetime_usec)
  end

  policies do
    policy action([:mark_read, :mark_all_read]) do
      authorize_if({Backfill.Checks.OwnNotification, []})
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:tenant_id, :user_id, :type, :title, :body, :severity, :link, :metadata])
    end

    update :mark_read do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        Ash.Changeset.force_change_attribute(changeset, :read_at, DateTime.utc_now())
      end)
    end

    update :mark_all_read do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        Ash.Changeset.force_change_attribute(changeset, :read_at, DateTime.utc_now())
      end)
    end

    read :unread_for_user do
      argument(:user_id, :uuid, allow_nil?: false)

      filter(expr(user_id == ^arg(:user_id) and is_nil(read_at)))

      prepare(fn query, _context ->
        Ash.Query.sort(query, inserted_at: :desc)
      end)
    end

    read :recent_for_user do
      argument(:user_id, :uuid, allow_nil?: false)
      argument(:limit, :integer, default: 20)

      filter(expr(user_id == ^arg(:user_id)))

      prepare(fn query, _context ->
        limit = Ash.Query.get_argument(query, :limit)

        query
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.Query.limit(limit)
      end)
    end
  end
end
