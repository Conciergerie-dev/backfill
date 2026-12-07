# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.AdminComponents do
  @moduledoc """
  Shared components for the system admin panel.
  """
  use BackfillWeb, :html

  attr(:current_page, :atom, required: true)
  attr(:current_user, :map, required: true)
  slot(:inner_block, required: true)

  def admin_layout(assigns) do
    ~H"""
    <div class="flex h-full bg-base-100">
      <aside class="w-56 bg-base-200 border-r border-neutral/50 flex flex-col shrink-0">
        <div class="px-4 py-4 border-b border-neutral/30">
          <.link navigate="/admin" class="text-lg font-bold text-base-content">
            Admin Panel
          </.link>
        </div>
        <nav class="flex-1 px-3 py-4 space-y-1 overflow-y-auto">
          <.admin_nav_item
            label="Dashboard"
            icon="hero-chart-bar-square"
            href="/admin"
            active={@current_page == :admin_dashboard}
          />
          <.admin_nav_item
            label="Companies"
            icon="hero-building-office-2"
            href="/admin/companies"
            active={@current_page == :admin_companies}
          />
          <.admin_nav_item
            label="Provision Account"
            icon="hero-paper-airplane"
            href="/admin/provision"
            active={@current_page == :admin_provision}
          />
          <.admin_nav_item
            label="Users"
            icon="hero-users"
            href="/admin/users"
            active={@current_page == :admin_users}
          />
          <.admin_nav_item
            label="Feature Flags"
            icon="hero-flag"
            href="/admin/feature-flags"
            active={@current_page == :admin_feature_flags}
          />
          <.admin_nav_item
            label="Notifications"
            icon="hero-bell"
            href="/admin/notifications"
            active={@current_page == :admin_notifications}
          />
          <.admin_nav_item
            label="Audit Log"
            icon="hero-clipboard-document-list"
            href="/admin/audit-log"
            active={@current_page == :admin_audit_log}
          />
          <div class="divider my-2"></div>
          <.admin_nav_item
            label="LiveDashboard"
            icon="hero-bolt"
            href="/admin/dashboard/home"
          />
          <.admin_nav_item
            label="Oban Jobs"
            icon="hero-cube"
            href="/admin/oban"
          />
        </nav>
        <div class="px-3 py-4 border-t border-neutral/30">
          <.link
            navigate="/dashboard"
            class="flex items-center gap-2 px-3 py-2 text-sm text-base-content/70 hover:text-base-content hover:bg-base-300/50 rounded-md transition-colors"
          >
            <.icon name="hero-arrow-left" class="size-4" />
            Back to App
          </.link>
        </div>
      </aside>
      <div class="flex-1 flex flex-col min-w-0 overflow-hidden">
        <header class="border-b border-neutral/30 bg-base-100 px-6 py-3 shrink-0">
          <div class="flex items-center justify-between">
            <div></div>
            <div class="flex items-center gap-2 text-sm text-base-content/60">
              <.icon name="hero-shield-check" class="size-4" />
              <span>{@current_user.email}</span>
            </div>
          </div>
        </header>
        <main class="flex-1 overflow-auto p-6">
          {render_slot(@inner_block)}
        </main>
      </div>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:icon, :string, required: true)
  attr(:href, :string, required: true)
  attr(:active, :boolean, default: false)

  defp admin_nav_item(assigns) do
    ~H"""
    <.link
      navigate={@href}
      class={[
        "flex items-center gap-3 px-3 py-2 rounded-md text-sm font-medium transition-colors",
        @active && "bg-base-300 text-base-content",
        not @active && "text-base-content/70 hover:bg-base-300/50 hover:text-base-content"
      ]}
    >
      <.icon name={@icon} class="size-5 shrink-0" />
      <span>{@label}</span>
    </.link>
    """
  end

  @doc """
  Renders a stats card for the admin dashboard.
  """
  attr(:label, :string, required: true)
  attr(:value, :any, required: true)
  attr(:icon, :string, default: nil)

  def stat_card(assigns) do
    ~H"""
    <div class="bg-base-200 rounded-lg p-4 border border-neutral/30">
      <div class="flex items-center justify-between">
        <p class="text-sm text-base-content/60">{@label}</p>
        <.icon :if={@icon} name={@icon} class="size-5 text-base-content/40" />
      </div>
      <p class="text-2xl font-bold text-base-content mt-1">{@value}</p>
    </div>
    """
  end

  @doc """
  Renders a status badge.
  """
  attr(:status, :any, required: true)

  def status_badge(assigns) do
    ~H"""
    <span class={[
      "px-2 py-0.5 text-xs font-medium rounded-full",
      badge_class(@status)
    ]}>
      {format_status(@status)}
    </span>
    """
  end

  defp badge_class(:active), do: "bg-success/20 text-success"
  defp badge_class(:trialing), do: "bg-info/20 text-info"
  defp badge_class(:canceled), do: "bg-error/20 text-error"
  defp badge_class(:past_due), do: "bg-warning/20 text-warning"
  defp badge_class(:admin), do: "bg-primary/20 text-primary"
  defp badge_class(:member), do: "bg-base-300 text-base-content/70"
  defp badge_class(:accepted), do: "bg-success/20 text-success"
  defp badge_class(:pending), do: "bg-warning/20 text-warning"
  defp badge_class(true), do: "bg-success/20 text-success"
  defp badge_class(false), do: "bg-base-300 text-base-content/70"
  defp badge_class(_), do: "bg-base-300 text-base-content/70"

  defp format_status(status) when is_atom(status),
    do: status |> to_string() |> String.replace("_", " ")

  defp format_status(true), do: "yes"
  defp format_status(false), do: "no"
  defp format_status(status), do: to_string(status)

  @doc """
  Renders simple pagination.
  """
  attr(:page, :integer, required: true)
  attr(:total, :integer, required: true)
  attr(:per_page, :integer, default: 25)

  def pagination(assigns) do
    total_pages = max(1, ceil(assigns.total / assigns.per_page))
    assigns = assign(assigns, :total_pages, total_pages)

    ~H"""
    <div :if={@total_pages > 1} class="flex flex-wrap items-center justify-end gap-x-3 gap-y-2 pt-4">
      <p class="text-sm text-base-content/60">
        Showing {(@page - 1) * @per_page + 1}-{min(@page * @per_page, @total)} of {@total}
      </p>
      <div class="flex gap-1">
        <button
          :if={@page > 1}
          phx-click="paginate"
          phx-value-page={@page - 1}
          class="btn btn-sm btn-ghost"
        >
          Prev
        </button>
        <button
          :if={@page < @total_pages}
          phx-click="paginate"
          phx-value-page={@page + 1}
          class="btn btn-sm btn-ghost"
        >
          Next
        </button>
      </div>
    </div>
    """
  end
end
