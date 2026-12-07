# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Notifications do
  @moduledoc """
  Domain for the notification system.

  Provides in-app notifications and email delivery for system events
  such as import failures, connection health changes, and team invites.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    resource Backfill.Resources.DigestRecipientSend do
      define(:create_digest_recipient_send, action: :create)
      define(:list_digest_recipient_sends, action: :read)
    end

    resource Backfill.Resources.Notification do
      define(:create_notification, action: :create)
      define(:mark_notification_read, action: :mark_read)
      define(:list_unread_notifications, action: :unread_for_user, args: [:user_id])
      define(:list_recent_notifications, action: :recent_for_user, args: [:user_id, :limit])
    end

    resource Backfill.Resources.NotificationPreference do
      define(:create_notification_preference, action: :create)
      define(:update_notification_preference, action: :update)
      define(:list_notification_preferences, action: :for_user, args: [:user_id])

      define(:get_notification_preference,
        action: :by_user_and_category,
        args: [:user_id, :category],
        get?: true
      )
    end

    resource Backfill.Resources.DigestSend do
      define(:create_digest_send, action: :create)

      define(:get_digest_send,
        action: :by_tenant_kind_period,
        args: [:tenant_id, :digest_kind, :period_start],
        get?: true
      )
    end
  end
end
