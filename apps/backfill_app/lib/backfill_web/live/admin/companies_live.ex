# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.CompaniesLive do
  use BackfillWeb, :live_view

  alias Backfill.Actor
  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Companies")
      |> assign(:current_page, :admin_companies)
      |> assign(:fullscreen, true)
      |> assign(:search, "")
      |> assign(:page, 1)
      |> assign(:tenants, [])
      |> assign(:total, 0)
      |> assign(:tenant_counts, %{})
      |> assign(:company, nil)
      |> assign(:members, [])
      |> assign(:user_count, 0)
      |> assign(:edit_mode, false)
      |> assign(:form, nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = apply_action(socket, socket.assigns.live_action, params)
    {:noreply, socket}
  end

  defp apply_action(socket, :index, params) do
    search = params["search"] || ""

    socket =
      socket
      |> assign(:search, search)
      |> assign(:company, nil)

    if connected?(socket) do
      load_companies(socket)
    else
      socket
    end
  end

  defp apply_action(socket, :show, %{"id" => id}) do
    if connected?(socket) do
      company = Admin.get_tenant!(id)
      members = Admin.list_tenant_members(id)
      user_count = Admin.tenant_user_count(id)

      socket
      |> assign(:page_title, company.name)
      |> assign(:company, company)
      |> assign(:members, members)
      |> assign(:user_count, user_count)
      |> assign(:edit_mode, false)
    else
      socket
      |> assign(:company, nil)
      |> assign(:members, [])
      |> assign(:user_count, 0)
      |> assign(:edit_mode, false)
    end
  end

  defp load_companies(socket) do
    {tenants, total} =
      Admin.list_tenants(
        search: socket.assigns.search,
        page: socket.assigns.page
      )

    tenant_counts =
      Map.new(tenants, fn t -> {t.id, Admin.tenant_user_count(t.id)} end)

    socket
    |> assign(:tenants, tenants)
    |> assign(:total, total)
    |> assign(:tenant_counts, tenant_counts)
  end

  @impl true
  def handle_event("search", %{"search" => search}, socket) do
    socket =
      socket
      |> assign(:search, search)
      |> assign(:page, 1)
      |> load_companies()

    {:noreply, socket}
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    socket =
      socket
      |> assign(:page, String.to_integer(page))
      |> load_companies()

    {:noreply, socket}
  end

  def handle_event("edit", _params, socket) do
    company = socket.assigns.company

    form =
      to_form(%{
        "name" => company.name
      })

    {:noreply, assign(socket, edit_mode: true, form: form)}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, edit_mode: false)}
  end

  def handle_event("save", %{"name" => name}, socket) do
    company = socket.assigns.company
    user = socket.assigns[:real_user] || socket.assigns.current_user
    actor = %{Actor.new(user, nil, nil) | ip_address: socket.assigns.actor.ip_address}

    case Admin.rename_company(company, name, actor) do
      {:ok, updated} ->
        socket =
          socket
          |> assign(:company, updated)
          |> assign(:edit_mode, false)
          |> put_flash(:success, "Company updated.")

        {:noreply, socket}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to update company.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <%= if @company do %>
        <.company_detail
          company={@company}
          members={@members}
          user_count={@user_count}
          edit_mode={@edit_mode}
          form={@form}
          current_user={@current_user}
        />
      <% else %>
        <.company_list
          tenants={@tenants}
          total={@total}
          tenant_counts={@tenant_counts}
          search={@search}
          page={@page}
        />
      <% end %>
    </.admin_layout>
    """
  end

  defp company_list(assigns) do
    ~H"""
    <div class="max-w-5xl">
      <h1 class="text-2xl font-bold text-base-content mb-6">Companies</h1>

      <div class="flex items-center gap-3 mb-4">
        <form phx-change="search" class="flex-1">
          <input
            type="text"
            name="search"
            value={@search}
            placeholder="Search by name or slug..."
            class="input input-bordered input-sm w-full max-w-xs"
            phx-debounce="300"
          />
        </form>
      </div>

      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Name</th>
              <th>Slug</th>
              <th>Users</th>
              <th>Created</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={tenant <- @tenants}
              class="hover:bg-base-200 cursor-pointer"
              phx-click={JS.navigate("/admin/companies/#{tenant.id}")}
            >
              <td class="font-medium">{tenant.name}</td>
              <td class="text-base-content/60">{tenant.slug}</td>
              <td>{Map.get(@tenant_counts, tenant.id, 0)}</td>
              <td class="text-base-content/60">{Calendar.strftime(tenant.inserted_at, "%b %d, %Y")}</td>
            </tr>
          </tbody>
        </table>
      </div>

      <.pagination page={@page} total={@total} />
    </div>
    """
  end

  defp company_detail(assigns) do
    ~H"""
    <div class="max-w-4xl">
      <div class="flex items-center gap-3 mb-6">
        <.link navigate="/admin/companies" class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-left" class="size-4" />
        </.link>
        <h1 class="text-2xl font-bold text-base-content">{@company.name}</h1>
      </div>

      <%= if @edit_mode do %>
        <.company_edit_form form={@form} company={@company} />
      <% else %>
        <div class="bg-base-200 rounded-lg p-6 mb-6 border border-neutral/30">
          <div class="flex justify-between items-start mb-4">
            <h2 class="text-lg font-semibold">Details</h2>
            <div class="flex gap-2">
              <button phx-click="edit" class="btn btn-sm btn-outline">Edit</button>
            </div>
          </div>
          <dl class="grid grid-cols-2 gap-x-6 gap-y-3 text-sm">
            <div>
              <dt class="text-base-content/60">Slug</dt>
              <dd class="font-medium">{@company.slug}</dd>
            </div>
            <div>
              <dt class="text-base-content/60">Users</dt>
              <dd>{@user_count}</dd>
            </div>
            <div>
              <dt class="text-base-content/60">Created</dt>
              <dd>{Calendar.strftime(@company.inserted_at, "%b %d, %Y")}</dd>
            </div>
          </dl>
        </div>
      <% end %>

      <h2 class="text-lg font-semibold text-base-content mb-3">Members</h2>
      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Email</th>
              <th>Name</th>
              <th>Role</th>
              <th>Status</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={member <- @members}>
              <td>{member.email || member.invited_email}</td>
              <td>{[member.first_name, member.last_name] |> Enum.filter(& &1) |> Enum.join(" ")}</td>
              <td><.status_badge status={member.role} /></td>
              <td><.status_badge status={member.invite_status} /></td>
              <td>
                <%= if member.user_id do %>
                  <form method="post" action={"/admin/impersonate/#{member.user_id}?tenant_id=#{@company.id}"}>
                    <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
                    <button type="submit" class="btn btn-xs btn-primary btn-outline">
                      Impersonate
                    </button>
                  </form>
                <% end %>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

    </div>
    """
  end

  defp company_edit_form(assigns) do
    ~H"""
    <div class="bg-base-200 rounded-lg p-6 mb-6 border border-neutral/30">
      <h2 class="text-lg font-semibold mb-4">Edit Company</h2>
      <form id="admin-company-edit" phx-submit="save" class="space-y-4">
        <div>
          <label class="label"><span class="label-text">Name</span></label>
          <input
            type="text"
            name="name"
            value={@form[:name].value}
            class="input input-bordered input-sm w-full max-w-sm"
          />
        </div>
        <div class="flex gap-2">
          <button type="submit" class="btn btn-sm btn-primary">Save</button>
          <button type="button" phx-click="cancel_edit" class="btn btn-sm btn-ghost">Cancel</button>
        </div>
      </form>
    </div>
    """
  end
end
