# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Notifications do
  @moduledoc """
  Central notification delivery module.

  Creates notification records, broadcasts to PubSub for real-time UI updates,
  and enqueues email delivery via Oban.

  ## Usage

      Backfill.Notifications.notify!(tenant_id, %{
        type: :import_failed,
        title: "Import failed: stripe",
        body: "payments import failed — connection timeout",
        severity: :critical,
        link: "/imports",
        metadata: %{import_job_id: "..."},
        user_id: nil  # nil = all accepted tenant users
      })
  """

  require Logger
  require Ash.Query

  alias Backfill.{Accounts, Emails, MailDelivery, NotificationPreferences, Repo}
  alias Backfill.Domains.Notifications, as: NotificationsDomain
  alias Backfill.Resources.{Tenant, TenantUser}
  alias Backfill.Workers.EmailWorker

  @doc """
  Creates notification(s) and broadcasts via PubSub.

  When `user_id` is nil, creates one notification per accepted tenant user and
  broadcasts each notification to that user's PubSub topic. This keeps read state
  and email delivery isolated per user.

  When `user_id` is set, creates a single notification for that specific user.

  Optionally enqueues email delivery for notification types that warrant email.
  """
  def notify!(tenant_id, attrs) do
    attrs = Map.put(attrs, :tenant_id, tenant_id)

    case create_notifications(attrs, tenant_id) do
      {:ok, [notification | _] = notifications} ->
        Enum.each(notifications, fn notification ->
          broadcast_to_user(notification.user_id, notification)
          maybe_enqueue_email(notification)
        end)

        {:ok, notification}

      {:ok, []} ->
        Logger.info("Skipped notification because tenant has no accepted users",
          tenant_id: tenant_id,
          type: attrs[:type]
        )

        {:ok, nil}

      {:error, reason} ->
        Logger.warning("Failed to create notification: #{inspect(reason)}",
          tenant_id: tenant_id,
          type: attrs[:type]
        )

        {:error, reason}
    end
  end

  @doc """
  Creates notifications for accepted admin users in a tenant.
  """
  def notify_admins!(tenant_id, attrs) do
    notify_matching_users!(tenant_id, attrs, roles: [:admin])
  end

  @doc """
  Returns accepted admin user ids for a tenant.
  """
  def admin_user_ids(tenant_id) do
    tenant_user_ids(tenant_id, roles: [:admin])
  end

  @doc """
  Sends a category email to accepted admin users without creating bell notifications.
  """
  def email_admins!(tenant_id, attrs, category) do
    with {:ok, user_ids} <- admin_user_ids(tenant_id) do
      email_users!(tenant_id, user_ids, attrs, category)
    end
  end

  @doc """
  Sends a category email to specific users without creating bell notifications.
  """
  def email_users!(tenant_id, user_ids, attrs, category) when is_list(user_ids) do
    user_ids
    |> Accounts.get_users_by_ids()
    |> Enum.reduce([], fn user, failures ->
      case maybe_deliver_direct_email(tenant_id, user, attrs, category) do
        :ok -> failures
        {:error, reason} -> [{user.id, reason} | failures]
      end
    end)
    |> case do
      [] -> :ok
      failures -> {:error, {:notification_email_delivery_failed, Enum.reverse(failures)}}
    end
  end

  @doc """
  Returns the count of unread notifications for a user in a tenant.
  """
  def unread_count(tenant_id, user_id) do
    case NotificationsDomain.list_unread_notifications(user_id, tenant: tenant_id) do
      {:ok, notifications} -> length(notifications)
      _ -> 0
    end
  end

  @doc """
  Returns recent notifications for a user in a tenant.
  """
  def list_recent(tenant_id, user_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)
    NotificationsDomain.list_recent_notifications(user_id, limit, tenant: tenant_id)
  end

  @doc """
  Marks a single notification as read.
  """
  def mark_read!(notification, tenant_id, opts \\ []) do
    opts =
      opts
      |> Keyword.put(:tenant, tenant_id)
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    NotificationsDomain.mark_notification_read(notification, opts)
  end

  @doc """
  Marks all unread notifications as read for a user in a tenant.
  """
  def mark_all_read!(tenant_id, user_id, opts \\ []) do
    opts =
      opts
      |> Keyword.put(:tenant, tenant_id)
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case NotificationsDomain.list_unread_notifications(user_id, tenant: tenant_id) do
      {:ok, notifications} ->
        Enum.each(notifications, fn n ->
          NotificationsDomain.mark_notification_read(n, opts)
        end)

        :ok

      _ ->
        :ok
    end
  end

  @doc """
  Subscribe to real-time notifications for a specific user.
  """
  def subscribe(user_id) do
    Phoenix.PubSub.subscribe(Backfill.PubSub, topic(user_id))
  end

  # -- Private --

  defp create_notifications(%{user_id: user_id} = attrs, tenant_id) when not is_nil(user_id) do
    case create_notification(attrs, tenant_id, user_id) do
      {:ok, notification} -> {:ok, [notification]}
      error -> error
    end
  end

  defp create_notifications(attrs, tenant_id) do
    with {:ok, user_ids} <- tenant_user_ids(tenant_id, []) do
      create_notifications_for_users(user_ids, attrs, tenant_id, [])
    end
  end

  defp create_notifications_for_users([], _attrs, _tenant_id, notifications) do
    {:ok, Enum.reverse(notifications)}
  end

  defp create_notifications_for_users([user_id | user_ids], attrs, tenant_id, notifications) do
    case create_notification(attrs, tenant_id, user_id) do
      {:ok, notification} ->
        create_notifications_for_users(user_ids, attrs, tenant_id, [notification | notifications])

      error ->
        error
    end
  end

  defp create_notification(attrs, tenant_id, user_id) do
    NotificationsDomain.create_notification(
      %{
        tenant_id: attrs.tenant_id,
        user_id: user_id,
        type: to_string(attrs.type),
        title: attrs.title,
        body: attrs.body,
        severity: attrs.severity,
        link: attrs[:link],
        metadata: attrs[:metadata] || %{}
      },
      tenant: tenant_id
    )
  end

  defp broadcast_to_user(user_id, notification) do
    Phoenix.PubSub.broadcast(
      Backfill.PubSub,
      topic(user_id),
      {:new_notification, notification}
    )
  end

  defp maybe_enqueue_email(notification) do
    if notification.metadata["send_email"] == false do
      :ok
    else
      maybe_enqueue_email_for_type(notification)
    end
  end

  defp maybe_enqueue_email_for_type(notification) do
    if EmailWorker.enqueue_type?(notification.type) do
      enqueue_email(notification)
    end
  end

  defp enqueue_email(notification) do
    args = %{
      "notification_id" => notification.id,
      "tenant_id" => notification.tenant_id,
      "user_id" => notification.user_id
    }

    EmailWorker.new(args, meta: %{tenant_id: args["tenant_id"]})
    |> Oban.insert()
  end

  defp notify_matching_users!(tenant_id, attrs, opts) do
    attrs = Map.put(attrs, :tenant_id, tenant_id)

    with {:ok, user_ids} <- tenant_user_ids(tenant_id, opts),
         {:ok, notifications} <- create_notifications_for_users(user_ids, attrs, tenant_id, []) do
      Enum.each(notifications, fn notification ->
        broadcast_to_user(notification.user_id, notification)
        maybe_enqueue_email(notification)
      end)

      {:ok, List.first(notifications)}
    end
  end

  defp deliver_direct_email(tenant_id, user, attrs, category) do
    assigns = direct_email_assigns(tenant_id, user, attrs, category)
    email = direct_email(category, user.email, assigns)

    case MailDelivery.deliver(email) do
      {:ok, _metadata} ->
        Logger.info("Notification email sent",
          tenant_id: tenant_id,
          user_id: user.id,
          type: attrs[:type]
        )

        :ok

      {:error, reason} ->
        Logger.error("Failed to send notification email",
          tenant_id: tenant_id,
          user_id: user.id,
          type: attrs[:type],
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp maybe_deliver_direct_email(tenant_id, user, attrs, category) do
    if NotificationPreferences.email_enabled?(tenant_id, user.id, category) do
      deliver_direct_email(tenant_id, user, attrs, category)
    else
      :ok
    end
  end

  defp direct_email_assigns(tenant_id, user, attrs, category) do
    metadata = attrs[:metadata] || %{}

    %{
      type: attrs[:type],
      title: attrs[:title],
      body: attrs[:body],
      link: attrs[:link],
      first_name: user.first_name,
      tenant_name: tenant_name(tenant_id),
      app_url: NotificationPreferences.base_url(),
      email_category: category,
      metadata: metadata,
      unsubscribe_url: direct_unsubscribe_url(tenant_id, user.id, category)
    }
    |> Map.merge(metadata)
  end

  defp direct_unsubscribe_url(tenant_id, user_id, category) do
    if NotificationPreferences.footer_unsubscribe_category?(category) do
      NotificationPreferences.unsubscribe_url(tenant_id, user_id, category)
    end
  end

  defp direct_email(:digest_daily, email, assigns), do: Emails.digest_notification(email, assigns)

  defp direct_email(:digest_weekly, email, assigns),
    do: Emails.digest_notification(email, assigns)

  defp direct_email(:operational, email, assigns), do: Emails.generic_notification(email, assigns)

  defp tenant_user_ids(tenant_id, opts) do
    roles = Keyword.get(opts, :roles, [])

    query =
      TenantUser
      |> Ash.Query.for_read(:for_tenant, %{tenant_id: tenant_id})
      |> Ash.Query.filter(invite_status == :accepted and not is_nil(user_id))
      |> Ash.Query.select([:user_id, :role])

    query =
      case roles do
        [] -> query
        roles -> Ash.Query.filter(query, role in ^roles)
      end

    case Ash.read(query, tenant: tenant_id) do
      {:ok, tenant_users} -> {:ok, Enum.map(tenant_users, & &1.user_id)}
      error -> error
    end
  end

  defp tenant_name(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      case Ash.get(Tenant, tenant_id, authorize?: false) do
        {:ok, %Tenant{name: name}} when is_binary(name) and name != "" -> name
        _ -> "your workspace"
      end
    end)
  end

  defp topic(user_id), do: "notifications:user:#{user_id}"
end
