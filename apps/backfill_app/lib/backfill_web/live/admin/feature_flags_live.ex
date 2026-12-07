# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.FeatureFlagsLive do
  use BackfillWeb, :live_view

  alias Backfill.FeatureFlags
  alias Backfill.Admin
  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Feature Flags")
      |> assign(:current_page, :admin_feature_flags)
      |> assign(:fullscreen, true)
      |> assign(:flags, [])
      |> assign(:tenants, [])
      |> assign(:expanded_flag, nil)
      |> assign(:tenant_search, "")
      |> assign(:tenant_results, [])
      |> assign(:selected_tenant, nil)

    if connected?(socket) do
      tenants = Backfill.Tenants.list_tenants()
      flags = build_flags(tenants)

      {:ok,
       socket
       |> assign(:flags, flags)
       |> assign(:tenants, tenants)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event("expand_flag", %{"key" => key}, socket) do
    current = socket.assigns.expanded_flag

    {:noreply,
     socket
     |> assign(:expanded_flag, if(current == key, do: nil, else: key))
     |> assign(:tenant_search, "")
     |> assign(:tenant_results, [])
     |> assign(:selected_tenant, nil)}
  end

  def handle_event("search_tenants", %{"value" => query}, socket) do
    query = String.trim(query)

    results =
      if String.length(query) >= 2 do
        q = String.downcase(query)

        socket.assigns.tenants
        |> Enum.filter(fn t ->
          String.contains?(String.downcase(t.name || ""), q) or
            String.contains?(String.downcase(t.slug || ""), q) or
            String.starts_with?(t.id, query)
        end)
        |> Enum.take(10)
      else
        []
      end

    {:noreply,
     socket
     |> assign(:tenant_search, query)
     |> assign(:tenant_results, results)
     |> assign(:selected_tenant, nil)}
  end

  def handle_event("select_tenant", %{"id" => id}, socket) do
    tenant = Enum.find(socket.assigns.tenants, &(&1.id == id))

    {:noreply,
     socket
     |> assign(:selected_tenant, tenant)
     |> assign(:tenant_search, "")
     |> assign(:tenant_results, [])}
  end

  def handle_event("clear_tenant", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_tenant, nil)
     |> assign(:tenant_search, "")
     |> assign(:tenant_results, [])}
  end

  def handle_event("add_override", %{"key" => key}, socket) do
    user = socket.assigns.current_user
    tenant = socket.assigns.selected_tenant

    if tenant do
      case FeatureFlags.set_override(key, tenant.id, true) do
        {:ok, _} ->
          Admin.log_action(user.id, "feature_flag.set_override", "tenant_feature", key, %{
            tenant_id: tenant.id
          })

          {:noreply,
           socket
           |> assign(:flags, build_flags(socket.assigns.tenants))
           |> assign(:selected_tenant, nil)
           |> assign(:tenant_search, "")
           |> assign(:tenant_results, [])
           |> put_flash(:success, "Enabled for #{tenant.name}.")}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Failed to add override.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Select a tenant first.")}
    end
  end

  def handle_event("remove_override", %{"id" => id, "tenant-id" => tenant_id}, socket) do
    user = socket.assigns.current_user

    with {:ok, tenant_feature} when not is_nil(tenant_feature) <-
           FeatureFlags.get_override(id, tenant_id),
         :ok <- FeatureFlags.remove_override(tenant_feature) do
      Admin.log_action(user.id, "feature_flag.remove_override", "tenant_feature", id)

      {:noreply,
       socket
       |> assign(:flags, build_flags(socket.assigns.tenants))
       |> put_flash(:success, "Override removed.")}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Failed to remove override.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <div class="max-w-5xl">
        <div class="mb-6">
          <h1 class="text-2xl font-bold text-base-content">Feature Flags</h1>
          <p class="text-sm text-base-content/60 mt-1">
            Flags are defined in code. Enable them per-tenant below.
          </p>
        </div>

        <div class="space-y-2">
          <div
            :for={{key, %{description: desc, overrides: overrides}} <- @flags}
            class="bg-base-200 rounded-lg border border-neutral/30"
          >
            <div
              phx-click="expand_flag"
              phx-value-key={key}
              class="flex items-center gap-4 px-4 py-3 cursor-pointer hover:bg-base-300/50 transition-colors rounded-t-lg"
            >
              <.icon
                name={if @expanded_flag == key, do: "hero-chevron-down", else: "hero-chevron-right"}
                class="size-4 shrink-0"
              />
              <div class="flex-1 min-w-0">
                <p class="font-mono text-sm font-medium">{key}</p>
                <p :if={desc} class="text-xs text-base-content/60 truncate">
                  {desc}
                </p>
              </div>
              <span class="text-xs text-base-content/60">
                {length(overrides)} tenant(s)
              </span>
            </div>

            <%= if @expanded_flag == key do %>
              <div class="border-t border-neutral/30 px-4 py-4 bg-base-100 space-y-4">
                <h4 class="text-xs font-semibold uppercase tracking-wider text-base-content/50">
                  Per-Tenant Overrides
                </h4>

                <%= if length(overrides) > 0 do %>
                  <div class="space-y-1">
                    <div
                      :for={override <- overrides}
                      class="flex items-center gap-3 px-3 py-2 rounded-lg bg-base-200/50"
                    >
                      <span class="flex-1 text-sm">
                        <span class="font-medium">{tenant_name(@tenants, override.tenant_id)}</span>
                        <span class="text-base-content/40 ml-1">{tenant_slug(@tenants, override.tenant_id)}</span>
                      </span>
                      <button
                        phx-click="remove_override"
                        phx-value-id={override.id}
                        phx-value-tenant-id={override.tenant_id}
                        class="btn btn-ghost btn-xs text-error/70 hover:text-error"
                      >
                        <.icon name="hero-x-mark" class="size-3.5" />
                      </button>
                    </div>
                  </div>
                <% end %>

                <div class="space-y-3 max-w-sm">
                  <div class="relative">
                    <%= if @selected_tenant do %>
                      <div class="flex items-center gap-2 px-3 py-2 bg-base-200 rounded-lg border border-neutral/30">
                        <span class="flex-1 text-sm">
                          <span class="font-medium">{@selected_tenant.name}</span>
                          <span class="text-base-content/40 ml-1">{@selected_tenant.slug}</span>
                        </span>
                        <button
                          type="button"
                          phx-click="clear_tenant"
                          class="btn btn-ghost btn-xs"
                        >
                          <.icon name="hero-x-mark" class="size-3.5" />
                        </button>
                      </div>
                    <% else %>
                      <input
                        type="text"
                        value={@tenant_search}
                        phx-keyup="search_tenants"
                        phx-debounce="200"
                        placeholder="Search tenants by name or ID..."
                        class="input input-bordered input-sm w-full"
                        autocomplete="off"
                      />
                      <%= if @tenant_results != [] do %>
                        <ul class="absolute z-10 mt-1 w-full bg-base-100 border border-neutral/30 rounded-lg shadow-lg max-h-48 overflow-y-auto">
                          <li
                            :for={t <- @tenant_results}
                            phx-click="select_tenant"
                            phx-value-id={t.id}
                            class="px-3 py-2 text-sm cursor-pointer hover:bg-base-200 first:rounded-t-lg last:rounded-b-lg"
                          >
                            <span class="font-medium">{t.name}</span>
                            <span class="text-xs text-base-content/40 ml-2">{t.slug}</span>
                          </li>
                        </ul>
                      <% end %>
                      <%= if @tenant_search != "" and @tenant_results == [] and String.length(@tenant_search) >= 2 do %>
                        <p class="text-xs text-base-content/40 mt-1">No tenants found.</p>
                      <% end %>
                    <% end %>
                  </div>

                  <%= if @selected_tenant do %>
                    <button
                      phx-click="add_override"
                      phx-value-key={key}
                      class="btn btn-sm btn-primary"
                    >
                      Enable for {@selected_tenant.name}
                    </button>
                  <% end %>
                </div>
              </div>
            <% end %>
          </div>
        </div>

        <div :if={@flags == []} class="text-center py-12 text-base-content/50">
          No feature flags defined in code.
        </div>
      </div>
    </.admin_layout>
    """
  end

  # Build a sorted list of {key, %{description, overrides}} from known_flags + DB
  defp build_flags(tenants) do
    FeatureFlags.known_flags()
    |> Enum.sort_by(fn {key, _} -> key end)
    |> Enum.map(fn {key, desc} ->
      overrides = FeatureFlags.list_overrides(key, tenants)
      {key, %{description: desc, overrides: overrides}}
    end)
  end

  defp tenant_name(tenants, tenant_id) do
    case Enum.find(tenants, &(&1.id == tenant_id)) do
      nil -> tenant_id
      t -> t.name
    end
  end

  defp tenant_slug(tenants, tenant_id) do
    case Enum.find(tenants, &(&1.id == tenant_id)) do
      nil -> ""
      t -> t.slug
    end
  end
end
