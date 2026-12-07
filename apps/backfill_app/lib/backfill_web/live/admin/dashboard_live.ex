# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.DashboardLive do
  use BackfillWeb, :live_view

  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    default_stats = %{
      total_companies: 0,
      total_users: 0,
      system_admin_count: 0,
      total_notifications: 0,
      notifications_last_24h: 0
    }

    socket =
      socket
      |> assign(:page_title, "Admin Dashboard")
      |> assign(:current_page, :admin_dashboard)
      |> assign(:fullscreen, true)
      |> assign(:stats, default_stats)

    if connected?(socket) do
      {:ok, assign(socket, :stats, Admin.dashboard_stats())}
    else
      {:ok, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <div class="max-w-5xl">
        <h1 class="text-2xl font-bold text-base-content mb-6">Dashboard</h1>

        <div class="grid grid-cols-2 md:grid-cols-3 gap-4 mb-8">
          <.stat_card label="Total Companies" value={@stats.total_companies} icon="hero-building-office-2" />
          <.stat_card label="Total Users" value={@stats.total_users} icon="hero-users" />
          <.stat_card label="System Admins" value={@stats.system_admin_count} icon="hero-shield-check" />
          <.stat_card label="Total Notifications" value={@stats.total_notifications} icon="hero-bell" />
          <.stat_card label="Notifications (24h)" value={@stats.notifications_last_24h} icon="hero-bell-alert" />
        </div>

        <h2 class="text-lg font-semibold text-base-content mb-4">Quick Links</h2>
        <div class="grid grid-cols-2 md:grid-cols-4 gap-3">
          <.link navigate="/admin/provision" class="btn btn-outline btn-sm">
            <.icon name="hero-paper-airplane" class="size-4" /> Provision
          </.link>
          <.link navigate="/admin/companies" class="btn btn-outline btn-sm">
            <.icon name="hero-building-office-2" class="size-4" /> Companies
          </.link>
          <.link navigate="/admin/users" class="btn btn-outline btn-sm">
            <.icon name="hero-users" class="size-4" /> Users
          </.link>
          <.link navigate="/admin/feature-flags" class="btn btn-outline btn-sm">
            <.icon name="hero-flag" class="size-4" /> Feature Flags
          </.link>
          <.link navigate="/admin/notifications" class="btn btn-outline btn-sm">
            <.icon name="hero-bell" class="size-4" /> Notifications
          </.link>
          <.link navigate="/admin/audit-log" class="btn btn-outline btn-sm">
            <.icon name="hero-clipboard-document-list" class="size-4" /> Audit Log
          </.link>
        </div>
      </div>
    </.admin_layout>
    """
  end
end
