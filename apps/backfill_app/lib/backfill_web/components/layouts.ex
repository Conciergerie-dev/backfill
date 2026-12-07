# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Layouts do
  @moduledoc """
  Shared application shells for LiveView and controller-rendered pages.
  """
  use BackfillWeb, :html

  def head_icons(assigns) do
    ~H"""
    <link rel="icon" type="image/svg+xml" href="/favicon.svg" />
    <link rel="icon" type="image/x-icon" href="/favicon.ico" />
    <link rel="apple-touch-icon" href="/apple-touch-icon.png" />
    <link rel="apple-touch-icon-precomposed" href="/apple-touch-icon.png" />
    """
  end

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr(:flash, :map, required: true, doc: "the map of flash messages")

  attr(:current_page, :atom,
    default: nil,
    doc: "the active navigation item for header highlighting"
  )

  attr(:current_user, :map, default: nil, doc: "the currently authenticated user")
  attr(:company, :map, default: nil, doc: "the current company (tenant)")
  attr(:tenant, :map, default: nil, doc: "alias for company (backwards compatibility)")

  attr(:open_inbox_count, :integer,
    default: 0,
    doc: "count of open inbox tasks"
  )

  attr(:shell_navigation, :map, default: nil)
  attr(:bank_accounts, :list, default: [], doc: "list of bank accounts for nav")

  attr(:current_bank_account_id, :string,
    default: nil,
    doc: "currently selected bank account ID"
  )

  attr(:fullscreen, :boolean,
    default: false,
    doc: "when true, hides sidebar for full-width views"
  )

  attr(:mode, :atom,
    default: :build,
    doc: "current mode of the application (e.g., :build, :review)"
  )

  attr(:user_tenants, :list,
    default: [],
    doc: "list of tenant_users the current user belongs to"
  )

  attr(:toolbar_width, :atom,
    default: :full,
    doc: ":full, :contained, or :wide - controls toolbar max-width"
  )

  attr(:scroll_mode, :atom,
    default: :pane,
    doc:
      ":pane keeps app content in the shell scroll pane; :document lets the browser own page scroll"
  )

  attr(:impersonating_as, :map,
    default: nil,
    doc: "when set, shows impersonation banner with user info"
  )

  attr(:unread_notification_count, :integer,
    default: 0,
    doc: "count of unread notifications for this user"
  )

  attr(:notifications, :list,
    default: [],
    doc: "recent notifications for dropdown display"
  )

  slot(:inner_block)

  def app(assigns) do
    # Get user from either current_scope (HTTP requests) or current_user (LiveView)
    user = get_user(assigns)

    # Get company from assigns (injected by ScopeContext hook as selected_tenant, or passed as company/tenant)
    company =
      Map.get(assigns, :company) || Map.get(assigns, :tenant) ||
        Map.get(assigns, :selected_tenant)

    navigation =
      case assigns[:shell_navigation] do
        %{ok?: true, result: result} ->
          result

        _ ->
          Map.take(assigns, [
            :open_inbox_count,
            :bank_accounts,
            :unlinked_gl_accounts,
            :unread_notification_count,
            :notifications
          ])
      end

    fullscreen = Map.get(assigns, :fullscreen, false)
    toolbar_width = Map.get(assigns, :toolbar_width, :full)
    scroll_mode = Map.get(assigns, :scroll_mode, :pane)

    assigns =
      assigns
      |> assign(:navigation, navigation)
      |> assign(:user, user)
      |> assign(:company, company)
      |> assign(:nav_visibility, get_nav_visibility(company))
      |> assign(:fullscreen, fullscreen)
      |> assign(:toolbar_width, toolbar_width)
      |> assign(:scroll_mode, scroll_mode)

    ~H"""
    <%!-- Impersonation Banner --%>
    <%= if Map.get(assigns, :impersonating_as) do %>
      <div class="bg-error text-error-content px-4 py-2 text-center text-sm font-medium shrink-0 z-[100] sticky top-0">
        Impersonating {Map.get(assigns, :impersonating_as).user.email}
        <.link href="/admin/impersonate" method="delete" class="underline font-bold ml-2">
          End Session
        </.link>
      </div>
    <% end %>
    <div
      id="app-layout"
      class={[
        "flex bg-base-300",
        if(@scroll_mode == :document, do: "overflow-visible", else: "overflow-hidden"),
        cond do
          @scroll_mode == :document && Map.get(assigns, :impersonating_as) ->
            "min-h-[calc(100vh-36px)]"

          @scroll_mode == :document ->
            "min-h-full"

          Map.get(assigns, :impersonating_as) ->
            "h-[calc(100vh-36px)]"

          true ->
            "h-full"
        end
      ]}
    >
      <%!-- Sidebar Navigation --%>
      <%= if @user && not @fullscreen do %>
        <BackfillWeb.Components.Nav.nav
          current_page={@current_page}
          current_user={@user}
          company={@company}
          user_tenants={Map.get(assigns, :user_tenants, [])}
          open_inbox_count={Map.get(@navigation, :open_inbox_count, 0)}
          bank_accounts={Map.get(@navigation, :bank_accounts, [])}
          unlinked_gl_accounts={Map.get(@navigation, :unlinked_gl_accounts, [])}
          current_bank_account_id={Map.get(assigns, :current_bank_account_id)}
          current_gl_account_id={Map.get(assigns, :current_gl_account_id)}
          is_admin={Map.get(assigns, :is_admin, false)}
          nav_visibility={@nav_visibility}
          impersonating={Map.get(assigns, :impersonating_as) != nil}
        />
      <% end %>

      <%!-- Main Content Area --%>
      <div
        data-main-content
        class={[
          "flex-1 flex flex-col bg-base-100",
          if(@scroll_mode == :document, do: "min-h-full", else: "h-full overflow-hidden"),
          @user && !@fullscreen && "lg:ml-64"
        ]}
      >
        <%!-- Top Toolbar --%>
        <%= if @user && not @fullscreen do %>
          <.global_toolbar
            user={@user}
            company={@company}
            toolbar_width={@toolbar_width}
            unread_notification_count={Map.get(@navigation, :unread_notification_count, 0)}
            notifications={Map.get(@navigation, :notifications, [])}
          />
        <% end %>

        <%!-- Page Content --%>
        <main class={
          if(@scroll_mode == :document,
            do: "flex-1 overflow-visible",
            else: "flex-1 min-h-0 overflow-auto"
          )
        }>
          <%= if assigns[:inner_content] do %>
            {@inner_content}
          <% else %>
            {render_slot(@inner_block)}
          <% end %>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr(:flash, :map, required: true, doc: "the map of flash messages")
  attr(:id, :string, default: "flash-group", doc: "the optional id of flash container")

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:success} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:info}
        title={gettext("Reconnecting")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:info}
        title={gettext("Reconnecting")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme-choice=light]_&]:left-1/3 [[data-theme-choice=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end

  # Helper to get user from either current_scope or current_user
  defp get_user(%{current_user: user}) when not is_nil(user) do
    user
  end

  defp get_user(%{current_scope: %{user: user}}) when not is_nil(user) do
    user
  end

  defp get_user(_assigns), do: nil

  defp get_nav_visibility(%{nav_visibility: nav_visibility}) when is_map(nav_visibility),
    do: nav_visibility

  defp get_nav_visibility(_), do: %{}

  @doc """
  Renders the global toolbar with search, notifications, and user menu.
  """
  attr(:user, :map, required: true)
  attr(:company, :map, default: nil)

  attr(:toolbar_width, :atom,
    default: :full,
    doc: ":full, :contained, or :wide - controls toolbar max-width"
  )

  attr(:unread_notification_count, :integer, default: 0)
  attr(:notifications, :list, default: [])

  def global_toolbar(assigns) do
    ~H"""
    <%!-- Toolbar - height matches nav company picker section --%>
    <div class="border-b border-neutral/30 bg-base-100/20 backdrop-blur-sm sticky top-0 z-[60]">
      <div class={[
        "flex items-center gap-4 px-4 pt-2 pb-2 w-full",
        @toolbar_width == :contained && "max-w-7xl mx-auto",
        @toolbar_width == :wide && "max-w-screen-2xl mx-auto"
      ]}>
        <%!-- Mobile Menu Button --%>
        <button
          type="button"
          class="flex lg:hidden items-center justify-center size-10 -ml-2 rounded-lg hover:bg-base-200 transition-colors"
          phx-click={
            JS.remove_class("hidden", to: "#nav-backdrop")
            |> JS.remove_class("-translate-x-full", to: "#main-nav")
          }
        >
          <.icon name="hero-bars-3" class="size-6 text-base-content/70" />
        </button>
        <%!-- Search Bar --%>
        <div class="relative flex-1 sm:max-w-2xl min-w-0" id="toolbar-search-container">
          <div class="flex items-center gap-2 px-3 rounded-md border border-neutral/50 bg-base-200/50 focus-within:bg-base-100 focus-within:border-base-content/20 focus-within:shadow-sm transition-all">
            <.icon name="hero-magnifying-glass" class="size-5 sm:size-4 text-base-content/40" />
            <input
              type="text"
              id="toolbar-search-input"
              placeholder="Search for anything"
              autocomplete="off"
              class="flex-1 text-sm bg-transparent text-base-content placeholder:text-base-content/40 focus:outline-none"
              phx-hook="ToolbarSearch"
            />
            <div class="hidden sm:flex items-center gap-1 text-xs text-base-content/40">
              <kbd class="px-1.5 py-0.5 rounded bg-base-300 font-sans">⌘</kbd>
              <kbd class="px-1.5 py-0.5 rounded bg-base-300 font-sans">K</kbd>
            </div>
          </div>
        </div>

        <button
          id="assistant-launcher"
          type="button"
          aria-label="Open chat"
          title="Open chat"
          aria-controls="assistant-panel"
          phx-click={JS.dispatch("assistant:open", to: "body")}
          class="btn btn-ghost btn-square btn-sm shrink-0"
        >
          <.icon name="hero-chat-bubble-left-right" class="size-5" />
        </button>

        <%!-- Spacer (hidden on mobile so search bar gets full width) --%>
        <div class="hidden sm:block flex-1 min-w-0"></div>

        <%!-- Right Side --%>
        <div class="flex items-center gap-2">
          <%!-- Notifications Dropdown --%>
          <div class="dropdown dropdown-end relative z-[120]">
            <button
              type="button"
              tabindex="0"
              class="relative flex items-center justify-center size-10 rounded-full hover:bg-base-200 transition-colors cursor-pointer"
              title="Notifications"
            >
              <.icon name="hero-bell" class="size-5 text-base-content/60" />
              <%= if @unread_notification_count > 0 do %>
                <span class="absolute top-1 right-1 flex items-center justify-center min-w-[18px] h-[18px] px-1 text-[10px] font-bold text-white bg-error rounded-full">
                  {if @unread_notification_count > 99, do: "99+", else: @unread_notification_count}
                </span>
              <% end %>
            </button>
            <div
              tabindex="0"
              class="dropdown-content z-[120] mt-2 w-80 rounded-xl border border-neutral/50 bg-base-100 shadow-xl"
            >
              <div class="flex items-center justify-between px-4 py-3 border-b border-neutral/50">
                <p class="text-sm font-medium text-base-content">Notifications</p>
                <%= if @unread_notification_count > 0 do %>
                  <span class="text-xs text-base-content/50">
                    {@unread_notification_count} unread
                  </span>
                <% end %>
              </div>
              <%= if Enum.empty?(@notifications) do %>
                <div class="py-8 text-center">
                  <.icon
                    name="hero-bell-slash"
                    class="size-8 mx-auto mb-2 text-base-content/30"
                  />
                  <p class="text-sm text-base-content/50">No notifications yet</p>
                </div>
              <% else %>
                <div class="max-h-80 overflow-y-auto divide-y divide-neutral/30">
                  <%= for notification <- @notifications do %>
                    <div
                      phx-click={
                        JS.push("mark_notification_read",
                          value: %{id: notification.id, link: notification.link || "/dashboard"}
                        )
                      }
                      class={"flex gap-3 px-4 py-3 hover:bg-base-200 transition-colors cursor-pointer #{if is_nil(notification.read_at), do: "bg-primary/5", else: ""}"}
                    >
                      <div class="flex-shrink-0 mt-0.5">
                        <.notification_severity_dot severity={notification.severity} />
                      </div>
                      <div class="flex-1 min-w-0">
                        <p class={"text-sm #{if is_nil(notification.read_at), do: "font-medium text-base-content", else: "text-base-content/70"}"}>
                          {notification.title}
                        </p>
                        <p class="text-xs text-base-content/50 mt-0.5 line-clamp-2">
                          {notification.body}
                        </p>
                        <p class="text-xs text-base-content/40 mt-1">
                          {format_notification_time(notification.inserted_at)}
                        </p>
                      </div>
                      <%= if is_nil(notification.read_at) do %>
                        <div class="flex-shrink-0 mt-2">
                          <span class="block size-2 rounded-full bg-primary"></span>
                        </div>
                      <% end %>
                    </div>
                  <% end %>
                </div>
              <% end %>
              <div class="border-t border-neutral/50 px-4 py-2">
                <.link
                  navigate="/notifications"
                  class="block rounded-md px-2 py-1.5 text-center text-xs font-medium text-primary hover:bg-primary/10"
                >
                  View all notifications
                </.link>
              </div>
            </div>
          </div>

          <%!-- User Avatar Dropdown --%>
          <div class="dropdown dropdown-end">
            <button
              type="button"
              tabindex="0"
              aria-label="Open user menu"
              class="flex items-center justify-center size-10 rounded-full bg-base-300 hover:ring-2 hover:ring-primary/50 transition-all overflow-hidden cursor-pointer"
            >
              <%= if @user.name && String.length(@user.name) > 0 do %>
                <span class="text-sm font-medium text-base-content">
                  {user_initials(@user)}
                </span>
              <% else %>
                <.icon name="hero-user" class="size-5 text-base-content/60" />
              <% end %>
            </button>

            <%!-- Dropdown Menu --%>
            <div
              tabindex="0"
              class="dropdown-content z-50 mt-2 w-64 rounded-xl border border-neutral/50 bg-base-100 shadow-xl"
            >
              <%!-- User Info Header --%>
              <div class="px-4 py-3 border-b border-neutral/50">
                <p class="text-sm font-medium text-base-content">
                  {@user.name || @user.email}
                </p>
                <p class="text-xs text-base-content/60 truncate">
                  {@user.email}
                </p>
              </div>

              <%!-- Menu Items --%>
              <div class="py-2">
                <.link
                  navigate="/account"
                  class="flex items-center gap-3 px-4 py-2 text-sm text-base-content/80 hover:bg-base-200 hover:text-base-content transition-colors"
                >
                  <.icon name="hero-user-circle" class="size-4" /> Profile
                </.link>
                <.link
                  navigate="/account"
                  class="flex items-center gap-3 px-4 py-2 text-sm text-base-content/80 hover:bg-base-200 hover:text-base-content transition-colors"
                >
                  <.icon name="hero-bell" class="size-4" /> Notifications
                </.link>
              </div>

              <%!-- Appearance Section --%>
              <div class="py-2 border-t border-neutral/50">
                <div class="px-4 py-2">
                  <div class="flex items-center justify-between">
                    <span class="text-sm text-base-content/80">Appearance</span>
                    <.theme_toggle />
                  </div>
                </div>
              </div>

              <%!-- Sign Out --%>
              <div class="py-2 border-t border-neutral/50">
                <.link
                  href="/log-out"
                  method="delete"
                  class="flex items-center gap-3 px-4 py-2 text-sm text-base-content/80 hover:bg-base-200 hover:text-base-content transition-colors"
                >
                  <.icon name="hero-arrow-right-on-rectangle" class="size-4" /> Sign out
                </.link>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp user_initials(%{name: name}) when is_binary(name) and byte_size(name) > 0 do
    name
    |> String.split(" ", trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  defp user_initials(%{email: email}) when is_binary(email) do
    email
    |> String.split("@")
    |> List.first()
    |> String.upcase()
    |> String.slice(0..1)
  end

  defp user_initials(_), do: "?"

  defp notification_severity_dot(%{severity: :critical} = assigns) do
    ~H"""
    <span class="block size-2 rounded-full bg-error mt-1.5"></span>
    """
  end

  defp notification_severity_dot(%{severity: :warning} = assigns) do
    ~H"""
    <span class="block size-2 rounded-full bg-warning mt-1.5"></span>
    """
  end

  defp notification_severity_dot(assigns) do
    ~H"""
    <span class="block size-2 rounded-full bg-info mt-1.5"></span>
    """
  end

  defp format_notification_time(nil), do: ""

  defp format_notification_time(datetime) do
    now = DateTime.utc_now()
    diff = DateTime.diff(now, datetime, :second)

    cond do
      diff < 60 -> "just now"
      diff < 3600 -> "#{div(diff, 60)}m ago"
      diff < 86400 -> "#{div(diff, 3600)}h ago"
      diff < 604_800 -> "#{div(diff, 86400)}d ago"
      true -> Calendar.strftime(datetime, "%b %d")
    end
  end

  @doc """
  Minimal layout for public-facing pages (no nav, no auth).
  Used for hosted invoice payment pages.
  """
  def pay(assigns) do
    ~H"""
    <div class="min-h-screen bg-gray-50 py-12 px-4 sm:px-6 lg:px-8">
      <%= if assigns[:inner_content] do %>
        {@inner_content}
      <% else %>
        {render_slot(@inner_block)}
      <% end %>
    </div>
    """
  end

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates("layouts/*")
end
