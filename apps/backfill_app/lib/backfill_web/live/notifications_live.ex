# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.NotificationsLive do
  @moduledoc """
  User-facing notification history.
  """
  use BackfillWeb, :live_view

  alias Backfill.Notifications

  @history_limit 100

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Notifications")
      |> assign(:current_page, :notifications)
      |> assign(:toolbar_width, :contained)
      |> assign(:notification_history_empty?, true)
      |> assign(:notification_history_count, 0)
      |> assign(:notification_history_unread_count, 0)
      |> stream(:notification_history, [], reset: true)

    socket =
      if connected?(socket) do
        load_notifications(socket)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("mark_all_notifications_read", _params, socket) do
    tenant_id = socket.assigns.selected_tenant.id
    user_id = socket.assigns.current_user.id

    Notifications.mark_all_read!(tenant_id, user_id, actor: socket.assigns[:actor])

    {:noreply,
     socket
     |> load_notifications()
     |> put_flash(:info, "Notifications marked read")}
  end

  def handle_event("open_notification", %{"id" => id}, socket) do
    notification = find_loaded_notification(socket, id)
    socket = maybe_mark_read(socket, notification)

    case notification && notification.link do
      link when is_binary(link) and link != "" -> {:noreply, push_navigate(socket, to: link)}
      _ -> {:noreply, load_notifications(socket)}
    end
  end

  def handle_event("mark_notification_read_history", %{"id" => id}, socket) do
    socket =
      socket
      |> find_loaded_notification(id)
      |> then(&maybe_mark_read(socket, &1))
      |> load_notifications()

    {:noreply, socket}
  end

  @impl true
  def handle_info({:new_notification, _notification}, socket) do
    {:noreply, load_notifications(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="notifications-page" class="mx-auto max-w-5xl px-4 py-8">
      <div class="mb-6 flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h1 class="text-2xl font-semibold text-base-content">Notifications</h1>
          <p class="mt-1 text-sm text-base-content/60">
            {@notification_history_count} total, {@notification_history_unread_count} unread
          </p>
        </div>

        <button
          id="mark-all-notifications-read"
          type="button"
          phx-click="mark_all_notifications_read"
          disabled={@notification_history_unread_count == 0}
          class="inline-flex items-center gap-2 rounded-full bg-primary px-4 py-2 text-sm font-medium text-primary-content transition hover:bg-primary/90 disabled:cursor-not-allowed disabled:opacity-50"
        >
          <.icon name="hero-check-circle" class="size-4" />
          Mark All Read
        </button>
      </div>

      <div
        id="notification-history"
        phx-update="stream"
        class="divide-y divide-neutral overflow-hidden rounded-lg border border-neutral bg-base-100"
      >
        <div class="hidden only:block p-10 text-center" id="notification-history-empty">
          <.icon name="hero-bell-slash" class="mx-auto mb-3 size-10 text-base-content/30" />
          <p class="text-sm text-base-content/60">No notifications yet</p>
        </div>

        <article
          :for={{dom_id, notification} <- @streams.notification_history}
          id={dom_id}
          class={[
            "flex flex-col gap-3 p-4 sm:flex-row sm:items-start sm:justify-between",
            is_nil(notification.read_at) && "bg-primary/5"
          ]}
        >
          <div class="min-w-0 flex-1">
            <div class="mb-1 flex items-center gap-2">
              <span class={[
                "size-2 rounded-full",
                severity_dot_class(notification.severity)
              ]}>
              </span>
              <h2 class={[
                "text-sm",
                is_nil(notification.read_at) && "font-semibold text-base-content",
                not is_nil(notification.read_at) && "font-medium text-base-content/70"
              ]}>
                {notification.title}
              </h2>
            </div>

            <p class="whitespace-pre-wrap text-sm text-base-content/70">{notification.body}</p>
            <p class="mt-2 text-xs text-base-content/40">
              {format_notification_time(notification.inserted_at)}
            </p>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <button
              :if={is_nil(notification.read_at)}
              type="button"
              phx-click="mark_notification_read_history"
              phx-value-id={notification.id}
              class="inline-flex items-center justify-center rounded-full border border-neutral px-3 py-1.5 text-xs font-medium text-base-content/70 transition hover:bg-base-200"
            >
              Mark Read
            </button>

            <button
              type="button"
              phx-click="open_notification"
              phx-value-id={notification.id}
              class="inline-flex items-center gap-1 rounded-full bg-base-200 px-3 py-1.5 text-xs font-medium text-base-content transition hover:bg-base-300"
            >
              Open
              <.icon name="hero-arrow-right" class="size-3.5" />
            </button>
          </div>
        </article>
      </div>
    </div>
    """
  end

  defp load_notifications(socket) do
    tenant_id = socket.assigns.selected_tenant.id
    user_id = socket.assigns.current_user.id

    notifications =
      case Notifications.list_recent(tenant_id, user_id, limit: @history_limit) do
        {:ok, notifications} -> notifications
        _ -> []
      end

    socket
    |> assign(:notification_history_empty?, notifications == [])
    |> assign(:notification_history_count, length(notifications))
    |> assign(:notification_history_unread_count, Enum.count(notifications, &is_nil(&1.read_at)))
    |> stream(:notification_history, notifications, reset: true)
  end

  defp find_loaded_notification(socket, id) do
    tenant_id = socket.assigns.selected_tenant.id
    user_id = socket.assigns.current_user.id

    case Notifications.list_recent(tenant_id, user_id, limit: @history_limit) do
      {:ok, notifications} -> Enum.find(notifications, &(&1.id == id))
      _ -> nil
    end
  end

  defp maybe_mark_read(socket, %{read_at: nil} = notification) do
    tenant_id = socket.assigns.selected_tenant.id
    Notifications.mark_read!(notification, tenant_id, actor: socket.assigns[:actor])
    socket
  end

  defp maybe_mark_read(socket, _notification), do: socket

  defp severity_dot_class(:critical), do: "bg-error"
  defp severity_dot_class(:warning), do: "bg-warning"
  defp severity_dot_class(_severity), do: "bg-info"

  defp format_notification_time(nil), do: ""

  defp format_notification_time(datetime) do
    Calendar.strftime(datetime, "%b %d, %Y at %I:%M %p")
  end
end
