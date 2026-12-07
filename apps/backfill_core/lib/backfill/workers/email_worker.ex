# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.EmailWorker do
  @moduledoc """
  Oban worker for sending notification emails.

  Receives a notification_id, loads the notification and target user,
  builds the appropriate email, and delivers via Swoosh.

  Uses Oban's unique constraint on notification_id/user_id to prevent duplicate
  sends without dropping per-user jobs created from a tenant-wide event.
  """
  use Oban.Worker,
    queue: :email,
    max_attempts: 5,
    unique: [keys: [:notification_id, :user_id], period: :infinity],
    tags: ["email"]

  require Logger

  alias Backfill.{Accounts, Emails, MailDelivery, NotificationPreferences}
  alias Backfill.Resources.{Notification, Tenant}

  @email_registry %{
    "import_failed" => %{builder: :import_failed, category: :operational, enqueue?: true},
    "connection_degraded" => %{
      builder: :connection_degraded,
      category: :operational,
      enqueue?: true
    },
    "connection_unhealthy" => %{
      builder: :connection_unhealthy,
      category: :operational,
      enqueue?: true
    },
    "connection_restored" => %{
      builder: :connection_restored,
      category: :operational,
      enqueue?: true
    },
    "connection_setup_failed" => %{
      builder: :generic_notification,
      category: :operational,
      enqueue?: false
    },
    "quarantine_spike" => %{
      builder: :generic_notification,
      category: :operational,
      enqueue?: false
    },
    "digest_daily" => %{builder: :digest_notification, category: :digest_daily, enqueue?: true},
    "digest_weekly" => %{builder: :digest_notification, category: :digest_weekly, enqueue?: true},
    "recurring_template_failed" => %{
      builder: :generic_notification,
      category: :operational,
      enqueue?: false
    },
    "invite_sent" => %{builder: :invite_sent, category: :operational, enqueue?: false},
    "invite_accepted" => %{
      builder: :generic_notification,
      category: :operational,
      enqueue?: false
    }
  }

  def enqueue_type?(type) do
    case Map.get(@email_registry, to_string(type)) do
      %{enqueue?: true} -> true
      _ -> false
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"notification_id" => notification_id, "tenant_id" => tenant_id} = args
      }) do
    with {:ok, notification} <- load_notification(notification_id, tenant_id),
         {:ok, email_config} <- email_config(notification),
         {:ok, recipient} <- resolve_user_email(notification, args),
         :ok <- ensure_email_enabled(notification, recipient.user_id, email_config),
         {:ok, email} <- build_email(notification, recipient, email_config) do
      case MailDelivery.deliver(email) do
        {:ok, _} ->
          Logger.info("Notification email sent",
            notification_id: notification_id,
            type: notification.type,
            to: recipient.email
          )

          :ok

        {:error, reason} ->
          Logger.error("Failed to send notification email: #{inspect(reason)}",
            notification_id: notification_id,
            type: notification.type
          )

          {:error, reason}
      end
    end
  end

  defp load_notification(notification_id, tenant_id) do
    case Ash.get(Notification, notification_id, tenant: tenant_id, authorize?: false) do
      {:ok, nil} -> {:cancel, :notification_not_found}
      {:ok, notification} -> {:ok, notification}
      {:error, _} -> {:cancel, :notification_not_found}
    end
  end

  defp resolve_user_email(notification, args) do
    # Use override user_id from args (for tenant-wide notifications sent to each user),
    # or fall back to the notification's user_id
    user_id = args["user_id"] || notification.user_id

    if user_id do
      recipient_for_tenant(user_id, notification.tenant_id)
    else
      {:cancel, :no_user_for_email}
    end
  end

  defp recipient_for_tenant(user_id, tenant_id) do
    with %{deactivated_at: nil} = user <- Accounts.get_user(user_id),
         {:ok, %{invite_status: :accepted}} <-
           Accounts.get_tenant_user_for_user_and_tenant(user_id, tenant_id) do
      {:ok, %{user_id: user.id, email: user.email, first_name: user.first_name}}
    else
      nil -> {:cancel, :user_not_found}
      %{deactivated_at: _} -> {:cancel, :user_inactive}
      _ -> {:cancel, :membership_inactive}
    end
  end

  defp email_config(notification) do
    case Map.fetch(@email_registry, to_string(notification.type)) do
      {:ok, config} -> {:ok, config}
      :error -> {:cancel, {:unsupported_notification_type, notification.type}}
    end
  end

  defp ensure_email_enabled(notification, user_id, %{category: category}) do
    if notification.metadata["send_email"] == false do
      {:cancel, :email_disabled_by_event}
    else
      ensure_preference_enabled(notification, user_id, category)
    end
  end

  defp ensure_preference_enabled(notification, user_id, category) do
    if NotificationPreferences.email_enabled?(notification.tenant_id, user_id, category) do
      :ok
    else
      {:cancel, {:email_disabled, category}}
    end
  end

  defp build_email(notification, recipient, %{builder: builder, category: category}) do
    unsubscribe_url =
      if NotificationPreferences.footer_unsubscribe_category?(category) do
        NotificationPreferences.unsubscribe_url(
          notification.tenant_id,
          recipient.user_id,
          category
        )
      end

    assigns = %{
      type: notification.type,
      title: notification.title,
      body: notification.body,
      link: notification.link,
      first_name: recipient.first_name,
      tenant_name: tenant_name(notification.tenant_id),
      app_url: NotificationPreferences.base_url(),
      metadata: notification.metadata || %{},
      connector: notification.metadata["connector"],
      connection_name: notification.metadata["connection_name"],
      status: notification.metadata["status"],
      plan: notification.metadata["plan"],
      invited_email: notification.metadata["invited_email"],
      email_category: category,
      unsubscribe_url: unsubscribe_url
    }

    {:ok, apply(Emails, builder, [recipient.email, assigns])}
  end

  defp tenant_name(tenant_id) do
    case Ash.get(Tenant, tenant_id, tenant: tenant_id, authorize?: false) do
      {:ok, %Tenant{name: name}} when is_binary(name) and name != "" -> name
      _ -> "your workspace"
    end
  end
end
