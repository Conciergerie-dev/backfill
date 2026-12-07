# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.AuditLogLive do
  use BackfillWeb, :live_view

  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Audit Log")
      |> assign(:current_page, :admin_audit_log)
      |> assign(:fullscreen, true)
      |> assign(:logs, [])
      |> assign(:total, 0)
      |> assign(:page, 1)
      |> assign(:action_filter, "")

    if connected?(socket) do
      {logs, total} = Admin.list_audit_logs()

      {:ok,
       socket
       |> assign(:logs, logs)
       |> assign(:total, total)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event("filter_action", %{"action" => action}, socket) do
    {logs, total} = Admin.list_audit_logs(action: action, page: 1)

    {:noreply,
     socket
     |> assign(:logs, logs)
     |> assign(:total, total)
     |> assign(:page, 1)
     |> assign(:action_filter, action)}
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    page = String.to_integer(page)
    {logs, total} = Admin.list_audit_logs(action: socket.assigns.action_filter, page: page)

    {:noreply,
     socket
     |> assign(:logs, logs)
     |> assign(:total, total)
     |> assign(:page, page)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <div class="max-w-6xl">
        <h1 class="text-2xl font-bold text-base-content mb-6">Audit Log</h1>

        <div class="flex items-center gap-3 mb-4">
          <form phx-change="filter_action">
            <select name="action" class="select select-bordered select-sm">
              <option value="" selected={@action_filter == ""}>All actions</option>
              <option value="company.update" selected={@action_filter == "company.update"}>
                Company Update
              </option>
              <option value="company.deactivate" selected={@action_filter == "company.deactivate"}>
                Company Deactivate
              </option>
              <option value="user.toggle_system_admin" selected={@action_filter == "user.toggle_system_admin"}>
                Toggle System Admin
              </option>
              <option value="user.deactivate" selected={@action_filter == "user.deactivate"}>
                User Deactivate
              </option>
              <option value="user.reactivate" selected={@action_filter == "user.reactivate"}>
                User Reactivate
              </option>
              <option value="impersonation.start" selected={@action_filter == "impersonation.start"}>
                Impersonation Start
              </option>
              <option value="impersonation.stop" selected={@action_filter == "impersonation.stop"}>
                Impersonation Stop
              </option>
              <option value="feature_flag.create" selected={@action_filter == "feature_flag.create"}>
                Flag Create
              </option>
              <option value="feature_flag.toggle" selected={@action_filter == "feature_flag.toggle"}>
                Flag Toggle
              </option>
              <option value="feature_flag.delete" selected={@action_filter == "feature_flag.delete"}>
                Flag Delete
              </option>
            </select>
          </form>
        </div>

        <div class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>Timestamp</th>
                <th>Admin</th>
                <th>Action</th>
                <th>Target</th>
                <th>Metadata</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={log <- @logs} class="hover:bg-base-200">
                <td class="text-xs text-base-content/60 whitespace-nowrap">
                  {Calendar.strftime(log.inserted_at, "%b %d, %Y %H:%M:%S")}
                </td>
                <td class="text-sm">{log.actor_email}</td>
                <td>
                  <span class="font-mono text-xs bg-base-200 px-1.5 py-0.5 rounded">
                    {log.action}
                  </span>
                </td>
                <td class="text-sm">
                  <span class="text-base-content/60">{log.target_type}:</span>
                  <span class="font-mono text-xs">{String.slice(log.target_id, 0..7)}..</span>
                </td>
                <td class="text-xs font-mono text-base-content/60 max-w-xs truncate">
                  {if log.metadata && log.metadata != %{}, do: Jason.encode!(log.metadata), else: "—"}
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div :if={@logs == []} class="text-center py-12 text-base-content/50">
          No audit log entries yet.
        </div>

        <.pagination page={@page} total={@total} per_page={50} />
      </div>
    </.admin_layout>
    """
  end
end
