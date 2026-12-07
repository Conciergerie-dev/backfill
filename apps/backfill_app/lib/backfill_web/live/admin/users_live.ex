# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.UsersLive do
  use BackfillWeb, :live_view

  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Users")
      |> assign(:current_page, :admin_users)
      |> assign(:fullscreen, true)
      |> assign(:search, "")
      |> assign(:system_admin_filter, "")
      |> assign(:status_filter, "")
      |> assign(:page, 1)
      |> assign(:users, [])
      |> assign(:total, 0)
      |> assign(:user_detail, nil)
      |> assign(:memberships, [])

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = apply_action(socket, socket.assigns.live_action, params)
    {:noreply, socket}
  end

  defp apply_action(socket, :index, _params) do
    socket = assign(socket, :user_detail, nil)

    if connected?(socket) do
      load_users(socket)
    else
      socket
    end
  end

  defp apply_action(socket, :show, %{"id" => id}) do
    if connected?(socket) do
      user = Admin.get_user!(id)
      memberships = Admin.get_user_memberships(id)

      socket
      |> assign(:page_title, user.email)
      |> assign(:user_detail, user)
      |> assign(:memberships, memberships)
    else
      socket
      |> assign(:user_detail, nil)
      |> assign(:memberships, [])
    end
  end

  defp load_users(socket) do
    {results, total} =
      Admin.list_users(
        search: socket.assigns.search,
        system_admin: socket.assigns.system_admin_filter,
        status: socket.assigns.status_filter,
        page: socket.assigns.page
      )

    socket
    |> assign(:users, results)
    |> assign(:total, total)
  end

  @impl true
  def handle_event("search", %{"search" => search}, socket) do
    socket =
      socket
      |> assign(:search, search)
      |> assign(:page, 1)
      |> load_users()

    {:noreply, socket}
  end

  def handle_event("filter_system_admin", %{"system_admin" => val}, socket) do
    socket =
      socket
      |> assign(:system_admin_filter, val)
      |> assign(:page, 1)
      |> load_users()

    {:noreply, socket}
  end

  def handle_event("filter_status", %{"status" => val}, socket) do
    socket =
      socket
      |> assign(:status_filter, val)
      |> assign(:page, 1)
      |> load_users()

    {:noreply, socket}
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    socket =
      socket
      |> assign(:page, String.to_integer(page))
      |> load_users()

    {:noreply, socket}
  end

  def handle_event("deactivate_user", _params, socket) do
    user = socket.assigns.user_detail
    actor = socket.assigns.current_user

    case Admin.deactivate_user(user) do
      {:ok, updated} ->
        Admin.log_action(actor.id, "user.deactivate", "user", user.id)

        {:noreply,
         socket
         |> assign(:user_detail, updated)
         |> put_flash(:success, "User deactivated.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to deactivate.")}
    end
  end

  def handle_event("reactivate_user", _params, socket) do
    user = socket.assigns.user_detail
    actor = socket.assigns.current_user

    case Admin.reactivate_user(user) do
      {:ok, updated} ->
        Admin.log_action(actor.id, "user.reactivate", "user", user.id)

        {:noreply,
         socket
         |> assign(:user_detail, updated)
         |> put_flash(:success, "User reactivated.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to reactivate.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <%= if @user_detail do %>
        <.user_detail user={@user_detail} memberships={@memberships} current_user={@current_user} />
      <% else %>
        <.user_list
          users={@users}
          total={@total}
          search={@search}
          system_admin_filter={@system_admin_filter}
          status_filter={@status_filter}
          page={@page}
        />
      <% end %>
    </.admin_layout>
    """
  end

  defp user_list(assigns) do
    ~H"""
    <div class="max-w-5xl">
      <h1 class="text-2xl font-bold text-base-content mb-6">Users</h1>

      <div class="flex items-center gap-3 mb-4">
        <form phx-change="search" class="flex-1">
          <input
            type="text"
            name="search"
            value={@search}
            placeholder="Search by email or name..."
            class="input input-bordered input-sm w-full max-w-xs"
            phx-debounce="300"
          />
        </form>
        <form phx-change="filter_system_admin">
          <select name="system_admin" class="select select-bordered select-sm">
            <option value="" selected={@system_admin_filter == ""}>All roles</option>
            <option value="yes" selected={@system_admin_filter == "yes"}>System admins</option>
            <option value="no" selected={@system_admin_filter == "no"}>Non-admins</option>
          </select>
        </form>
        <form phx-change="filter_status">
          <select name="status" class="select select-bordered select-sm">
            <option value="" selected={@status_filter == ""}>All statuses</option>
            <option value="active" selected={@status_filter == "active"}>Active</option>
            <option value="deactivated" selected={@status_filter == "deactivated"}>Deactivated</option>
          </select>
        </form>
      </div>

      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Email</th>
              <th>Name</th>
              <th>System Admin</th>
              <th>Companies</th>
              <th>Status</th>
              <th>Created</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={%{user: user, company_count: count} <- @users}
              class="hover:bg-base-200 cursor-pointer"
              phx-click={JS.navigate("/admin/users/#{user.id}")}
            >
              <td class="font-medium">{user.email}</td>
              <td>{Backfill.Accounts.User.full_name(user) || "—"}</td>
              <td>
                <.status_badge :if={user.is_system_admin} status={true} />
              </td>
              <td>{count}</td>
              <td>
                <%= if user.deactivated_at do %>
                  <span class="text-xs text-error">Deactivated</span>
                <% else %>
                  <span class="text-xs text-success">Active</span>
                <% end %>
              </td>
              <td class="text-base-content/60">{Calendar.strftime(user.inserted_at, "%b %d, %Y")}</td>
            </tr>
          </tbody>
        </table>
      </div>

      <.pagination page={@page} total={@total} />
    </div>
    """
  end

  defp user_detail(assigns) do
    ~H"""
    <div class="max-w-4xl">
      <div class="flex items-center gap-3 mb-6">
        <.link navigate="/admin/users" class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-left" class="size-4" />
        </.link>
        <h1 class="text-2xl font-bold text-base-content">{@user.email}</h1>
        <%= if @user.deactivated_at do %>
          <span class="badge badge-error badge-sm">Deactivated</span>
        <% end %>
      </div>

      <div class="bg-base-200 rounded-lg p-6 mb-6 border border-neutral/30">
        <div class="flex justify-between items-start mb-4">
          <h2 class="text-lg font-semibold">Details</h2>
          <div class="flex gap-2">
            <%= if @user.deactivated_at do %>
              <button
                phx-click="reactivate_user"
                data-confirm="Reactivate this user?"
                class="btn btn-sm btn-success btn-outline"
              >
                Reactivate
              </button>
            <% else %>
              <button
                phx-click="deactivate_user"
                data-confirm="Are you sure? This user will no longer be able to log in."
                class="btn btn-sm btn-error btn-outline"
              >
                Deactivate
              </button>
            <% end %>
          </div>
        </div>
        <dl class="grid grid-cols-2 gap-x-6 gap-y-3 text-sm">
          <div>
            <dt class="text-base-content/60">Name</dt>
            <dd class="font-medium">{Backfill.Accounts.User.full_name(@user) || "—"}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Email</dt>
            <dd>{@user.email}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Created</dt>
            <dd>{Calendar.strftime(@user.inserted_at, "%b %d, %Y")}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">System Admin</dt>
            <dd>
              <.status_badge status={@user.is_system_admin} />
            </dd>
          </div>
        </dl>
      </div>

      <h2 class="text-lg font-semibold text-base-content mb-3">Company Memberships</h2>
      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Company</th>
              <th>Role</th>
              <th>Status</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- @memberships}>
              <td>
                <.link navigate={"/admin/companies/#{m.tenant_id}"} class="link link-primary">
                  {m.tenant_name}
                </.link>
              </td>
              <td><.status_badge status={m.role} /></td>
              <td><.status_badge status={m.invite_status} /></td>
              <td>
                <form method="post" action={"/admin/impersonate/#{@user.id}?tenant_id=#{m.tenant_id}"}>
                  <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
                  <button type="submit" class="btn btn-xs btn-primary btn-outline">
                    Impersonate
                  </button>
                </form>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end
end
