# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.NotificationsLive do
  use BackfillWeb, :live_view

  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @notification_types ~w(invite_sent import_failed connection_degraded connection_unhealthy app_update)
  @severity_levels ~w(info warning critical)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Notifications")
      |> assign(:current_page, :admin_notifications)
      |> assign(:fullscreen, true)
      |> assign(:search, "")
      |> assign(:type_filter, "")
      |> assign(:severity_filter, "")
      |> assign(:tenant_filter, "")
      |> assign(:page, 1)
      |> assign(:notification, nil)
      |> assign(:tenants, [])
      |> assign(:tenant_users, [])
      |> assign(:show_send_form, false)
      |> assign(:notification_types, @notification_types)
      |> assign(:severity_levels, @severity_levels)

    if connected?(socket) do
      {:ok, assign(socket, :tenants, Backfill.Tenants.list_tenants())}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = apply_action(socket, socket.assigns.live_action, params)
    {:noreply, socket}
  end

  defp apply_action(socket, :index, params) do
    search = params["search"] || ""
    type = params["type"] || ""
    severity = params["severity"] || ""
    tenant_id = params["tenant_id"] || ""

    socket
    |> assign(:search, search)
    |> assign(:type_filter, type)
    |> assign(:severity_filter, severity)
    |> assign(:tenant_filter, tenant_id)
    |> assign(:notification, nil)
    |> assign(:page_title, "Notifications")
    |> load_notifications()
  end

  defp apply_action(socket, :show, %{"id" => id}) do
    notification = Admin.get_notification!(id)

    socket
    |> assign(:page_title, notification.title)
    |> assign(:notification, notification)
  end

  defp load_notifications(socket) do
    {notifications, total} =
      Admin.list_notifications(
        search: socket.assigns.search,
        type: socket.assigns.type_filter,
        severity: socket.assigns.severity_filter,
        tenant_id: socket.assigns.tenant_filter,
        page: socket.assigns.page
      )

    socket
    |> assign(:notifications, notifications)
    |> assign(:total, total)
  end

  @impl true
  def handle_event("search", %{"search" => search}, socket) do
    socket =
      socket
      |> assign(:search, search)
      |> assign(:page, 1)
      |> load_notifications()

    {:noreply, socket}
  end

  def handle_event("filter_type", %{"type" => type}, socket) do
    socket =
      socket
      |> assign(:type_filter, type)
      |> assign(:page, 1)
      |> load_notifications()

    {:noreply, socket}
  end

  def handle_event("filter_severity", %{"severity" => severity}, socket) do
    socket =
      socket
      |> assign(:severity_filter, severity)
      |> assign(:page, 1)
      |> load_notifications()

    {:noreply, socket}
  end

  def handle_event("filter_tenant", %{"tenant_id" => tenant_id}, socket) do
    socket =
      socket
      |> assign(:tenant_filter, tenant_id)
      |> assign(:page, 1)
      |> load_notifications()

    {:noreply, socket}
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    socket =
      socket
      |> assign(:page, String.to_integer(page))
      |> load_notifications()

    {:noreply, socket}
  end

  def handle_event("toggle_send_form", _params, socket) do
    {:noreply, assign(socket, show_send_form: !socket.assigns.show_send_form)}
  end

  def handle_event("load_tenant_users", %{"tenant_id" => ""}, socket) do
    {:noreply, assign(socket, tenant_users: [])}
  end

  def handle_event("load_tenant_users", %{"tenant_id" => tenant_id}, socket) do
    members = Admin.list_tenant_members(tenant_id)
    {:noreply, assign(socket, tenant_users: members)}
  end

  def handle_event("send_notification", params, socket) do
    user = socket.assigns.current_user
    tenant_id = params["tenant_id"]

    attrs = %{
      type: params["type"],
      severity: String.to_existing_atom(params["severity"]),
      title: params["title"],
      body: params["body"],
      link: if(params["link"] != "", do: params["link"]),
      user_id: if(params["user_id"] != "", do: params["user_id"])
    }

    result =
      if tenant_id == "" or is_nil(tenant_id) do
        tenant_ids = Enum.map(socket.assigns.tenants, & &1.id)
        Admin.send_notification(tenant_ids, attrs)
      else
        Admin.send_notification(tenant_id, attrs)
      end

    case result do
      {:ok, count} when is_integer(count) ->
        Admin.log_action(
          user.id,
          "notification.send",
          "notification",
          "all_tenants",
          %{type: attrs.type, title: attrs.title, tenant_count: count}
        )

        socket =
          socket
          |> assign(:show_send_form, false)
          |> assign(:tenant_users, [])
          |> load_notifications()
          |> put_flash(:success, "Notification sent to #{count} tenants.")

        {:noreply, socket}

      {:ok, _notification} ->
        Admin.log_action(
          user.id,
          "notification.send",
          "notification",
          tenant_id,
          %{type: attrs.type, title: attrs.title}
        )

        socket =
          socket
          |> assign(:show_send_form, false)
          |> assign(:tenant_users, [])
          |> load_notifications()
          |> put_flash(:success, "Notification sent.")

        {:noreply, socket}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Failed to send notification.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <%= if @notification do %>
        <.notification_detail notification={@notification} />
      <% else %>
        <.notification_list
          notifications={@notifications}
          total={@total}
          search={@search}
          type_filter={@type_filter}
          severity_filter={@severity_filter}
          tenant_filter={@tenant_filter}
          page={@page}
          tenants={@tenants}
          tenant_users={@tenant_users}
          show_send_form={@show_send_form}
          notification_types={@notification_types}
          severity_levels={@severity_levels}
        />
      <% end %>
    </.admin_layout>
    """
  end

  defp notification_list(assigns) do
    ~H"""
    <div class="max-w-5xl">
      <div class="flex items-center justify-between mb-6">
        <h1 class="text-2xl font-bold text-base-content">Notifications</h1>
        <button phx-click="toggle_send_form" class="btn btn-sm btn-primary">
          <.icon name="hero-paper-airplane" class="size-4" /> Send Notification
        </button>
      </div>

      <%= if @show_send_form do %>
        <.send_form
          tenants={@tenants}
          tenant_users={@tenant_users}
          notification_types={@notification_types}
          severity_levels={@severity_levels}
        />
      <% end %>

      <div class="flex flex-wrap items-center gap-3 mb-4">
        <form phx-change="search" class="flex-1 min-w-[200px]">
          <input
            type="text"
            name="search"
            value={@search}
            placeholder="Search by title or body..."
            class="input input-bordered input-sm w-full max-w-xs"
            phx-debounce="300"
          />
        </form>
        <form phx-change="filter_type">
          <select name="type" class="select select-bordered select-sm">
            <option value="" selected={@type_filter == ""}>All types</option>
            <option :for={t <- @notification_types} value={t} selected={@type_filter == t}>
              {format_type(t)}
            </option>
          </select>
        </form>
        <form phx-change="filter_severity">
          <select name="severity" class="select select-bordered select-sm">
            <option value="" selected={@severity_filter == ""}>All severities</option>
            <option :for={s <- @severity_levels} value={s} selected={@severity_filter == s}>
              {String.capitalize(s)}
            </option>
          </select>
        </form>
        <form phx-change="filter_tenant">
          <select name="tenant_id" class="select select-bordered select-sm">
            <option value="" selected={@tenant_filter == ""}>All tenants</option>
            <option :for={t <- @tenants} value={t.id} selected={@tenant_filter == t.id}>
              {t.name}
            </option>
          </select>
        </form>
      </div>

      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Title</th>
              <th>Type</th>
              <th>Severity</th>
              <th>Sent to</th>
              <th>Read</th>
              <th>Created</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={n <- @notifications}
              class="hover:bg-base-200 cursor-pointer"
              phx-click={JS.navigate("/admin/notifications/#{n.id}")}
            >
              <td class="font-medium max-w-[200px] truncate">{n.title}</td>
              <td><.type_badge type={n.type} /></td>
              <td><.severity_badge severity={n.severity} /></td>
              <td class="text-base-content/60">
                <%= if n.tenant_count > 1 do %>
                  <span class="font-medium">{n.tenant_name}</span>
                <% else %>
                  {n.tenant_name || "—"}
                  <span :if={n.user_email} class="text-xs"> / {n.user_email}</span>
                  <span :if={!n.user_email} class="text-xs"> / All users</span>
                <% end %>
              </td>
              <td>
                <%= if n.read_summary do %>
                  <span class="text-xs text-base-content/60">{n.read_summary}</span>
                <% else %>
                  <.status_badge status={n.read_at != nil} />
                <% end %>
              </td>
              <td class="text-base-content/60 whitespace-nowrap">
                {Calendar.strftime(n.inserted_at, "%b %d, %Y %H:%M")}
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@notifications == []} class="text-center py-12 text-base-content/50">
        No notifications found.
      </div>

      <.pagination page={@page} total={@total} />
    </div>
    """
  end

  defp notification_detail(assigns) do
    has_deliveries =
      is_list(assigns.notification.deliveries) and assigns.notification.deliveries != []

    assigns = assign(assigns, :has_deliveries, has_deliveries)

    ~H"""
    <div class="max-w-4xl">
      <div class="flex items-center gap-3 mb-6">
        <.link navigate="/admin/notifications" class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-left" class="size-4" />
        </.link>
        <h1 class="text-2xl font-bold text-base-content">{@notification.title}</h1>
        <.severity_badge severity={@notification.severity} />
      </div>

      <div class="bg-base-200 rounded-lg p-6 mb-6 border border-neutral/30">
        <h2 class="text-lg font-semibold mb-4">Details</h2>
        <dl class="grid grid-cols-2 gap-x-6 gap-y-3 text-sm">
          <div>
            <dt class="text-base-content/60">Type</dt>
            <dd><.type_badge type={@notification.type} /></dd>
          </div>
          <div>
            <dt class="text-base-content/60">Severity</dt>
            <dd><.severity_badge severity={@notification.severity} /></dd>
          </div>
          <div>
            <dt class="text-base-content/60">Sent to</dt>
            <dd class="font-medium">
              <%= if @has_deliveries do %>
                {length(@notification.deliveries)} tenants
              <% else %>
                {@notification.tenant_name || "—"}
              <% end %>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">User</dt>
            <dd>{@notification.user_email || "All users"}</dd>
          </div>
          <div :if={!@has_deliveries}>
            <dt class="text-base-content/60">Read Status</dt>
            <dd>
              <%= if @notification.read_at do %>
                <span class="text-success">Read at {Calendar.strftime(@notification.read_at, "%b %d, %Y %H:%M")}</span>
              <% else %>
                <span class="text-warning">Unread</span>
              <% end %>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Created</dt>
            <dd>{Calendar.strftime(@notification.inserted_at, "%b %d, %Y %H:%M")}</dd>
          </div>
          <div :if={@notification.link} class="col-span-2">
            <dt class="text-base-content/60">Link</dt>
            <dd class="font-mono text-xs">{@notification.link}</dd>
          </div>
          <div class="col-span-2">
            <dt class="text-base-content/60">Body</dt>
            <dd class="mt-1 whitespace-pre-wrap">{@notification.body}</dd>
          </div>
        </dl>
      </div>

      <div :if={@has_deliveries} class="bg-base-200 rounded-lg p-6 mb-6 border border-neutral/30">
        <h2 class="text-lg font-semibold mb-4">
          Delivery Status
          <span class="text-sm font-normal text-base-content/60">
            ({Enum.count(@notification.deliveries, & &1.read_at)}/{length(@notification.deliveries)} read)
          </span>
        </h2>
        <div class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>Tenant</th>
                <th>Read</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={d <- @notification.deliveries}>
                <td>{d.tenant_name || d.tenant_id}</td>
                <td>
                  <%= if d.read_at do %>
                    <span class="text-success text-xs">Read at {Calendar.strftime(d.read_at, "%b %d, %Y %H:%M")}</span>
                  <% else %>
                    <span class="text-warning text-xs">Unread</span>
                  <% end %>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div :if={@notification.metadata && @notification.metadata != %{} && non_batch_metadata(@notification.metadata) != %{}} class="bg-base-200 rounded-lg p-6 border border-neutral/30">
        <h2 class="text-lg font-semibold mb-4">Metadata</h2>
        <dl class="space-y-2 text-sm">
          <div :for={{key, value} <- non_batch_metadata(@notification.metadata)} class="flex gap-4">
            <dt class="text-base-content/60 font-mono min-w-[120px]">{key}</dt>
            <dd class="font-mono text-xs">{inspect(value)}</dd>
          </div>
        </dl>
      </div>
    </div>
    """
  end

  defp send_form(assigns) do
    ~H"""
    <div class="bg-base-200 rounded-lg p-4 mb-4 border border-neutral/30">
      <h3 class="text-sm font-semibold mb-3">Send Notification</h3>
      <form phx-submit="send_notification" class="space-y-3">
        <div class="grid grid-cols-2 gap-3">
          <div>
            <label class="label"><span class="label-text">Tenant</span></label>
            <select
              name="tenant_id"
              class="select select-bordered select-sm w-full"
              phx-change="load_tenant_users"
            >
              <option value="">All tenants</option>
              <option :for={t <- @tenants} value={t.id}>{t.name}</option>
            </select>
          </div>
          <div :if={@tenant_users != []}>
            <label class="label"><span class="label-text">User (optional)</span></label>
            <select name="user_id" class="select select-bordered select-sm w-full">
              <option value="">All users</option>
              <option :for={u <- @tenant_users} value={u.user_id}>{u.email}</option>
            </select>
          </div>
          <div>
            <label class="label"><span class="label-text">Type</span></label>
            <select name="type" class="select select-bordered select-sm w-full" required>
              <option :for={t <- @notification_types} value={t}>{format_type(t)}</option>
            </select>
          </div>
          <div>
            <label class="label"><span class="label-text">Severity</span></label>
            <select name="severity" class="select select-bordered select-sm w-full" required>
              <option :for={s <- @severity_levels} value={s}>{String.capitalize(s)}</option>
            </select>
          </div>
        </div>
        <div>
          <label class="label"><span class="label-text">Title</span></label>
          <input
            type="text"
            name="title"
            class="input input-bordered input-sm w-full"
            required
            placeholder="Notification title"
          />
        </div>
        <div>
          <label class="label"><span class="label-text">Body</span></label>
          <textarea
            name="body"
            class="textarea textarea-bordered textarea-sm w-full"
            rows="3"
            required
            placeholder="Notification body text"
          ></textarea>
        </div>
        <div>
          <label class="label"><span class="label-text">Link (optional)</span></label>
          <input
            type="text"
            name="link"
            class="input input-bordered input-sm w-full"
            placeholder="/imports or https://..."
          />
        </div>
        <div class="flex gap-2">
          <button type="submit" class="btn btn-sm btn-primary">Send</button>
          <button type="button" phx-click="toggle_send_form" class="btn btn-sm btn-ghost">
            Cancel
          </button>
        </div>
      </form>
    </div>
    """
  end

  defp type_badge(assigns) do
    ~H"""
    <span class={[
      "px-2 py-0.5 text-xs font-medium rounded-full",
      type_badge_class(@type)
    ]}>
      {format_type(@type)}
    </span>
    """
  end

  defp severity_badge(assigns) do
    ~H"""
    <span class={[
      "px-2 py-0.5 text-xs font-medium rounded-full",
      severity_badge_class(@severity)
    ]}>
      {format_severity(@severity)}
    </span>
    """
  end

  defp type_badge_class("invite_sent"), do: "bg-info/20 text-info"
  defp type_badge_class("import_failed"), do: "bg-error/20 text-error"
  defp type_badge_class("connection_degraded"), do: "bg-warning/20 text-warning"
  defp type_badge_class("connection_unhealthy"), do: "bg-error/20 text-error"
  defp type_badge_class(_), do: "bg-base-300 text-base-content/70"

  defp severity_badge_class("info"), do: "bg-info/20 text-info"
  defp severity_badge_class("warning"), do: "bg-warning/20 text-warning"
  defp severity_badge_class("critical"), do: "bg-error/20 text-error"
  defp severity_badge_class(_), do: "bg-base-300 text-base-content/70"

  defp format_type(type) when is_binary(type), do: type |> String.replace("_", " ")
  defp format_type(type), do: type |> to_string() |> format_type()

  defp format_severity(s) when is_binary(s), do: String.capitalize(s)
  defp format_severity(s), do: s |> to_string() |> format_severity()

  defp non_batch_metadata(metadata) when is_map(metadata), do: Map.delete(metadata, "batch_id")
  defp non_batch_metadata(_), do: %{}
end
