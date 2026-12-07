# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DestinationConfigLive do
  use BackfillWeb, :live_view

  alias Backfill.Domains.Platform
  alias Backfill.Resources.TenantDestination

  defp available_destinations do
    [
      {"CSV Export", "csv_export"}
    ]
  end

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]
    is_admin = tenant_user && tenant_user.role == :admin

    unless is_admin do
      {:ok, push_navigate(socket, to: "/")}
    else
      tenant = socket.assigns[:tenant] || socket.assigns[:selected_tenant]

      socket =
        socket
        |> assign(:tenant, tenant)
        |> assign(:page_title, "Destinations")
        |> assign(:destinations, [])

      socket =
        if connected?(socket) do
          load_destinations(socket)
        else
          socket
        end

      {:ok, socket}
    end
  end

  defp load_destinations(socket) do
    destinations =
      TenantDestination
      |> Ash.Query.sort(:destination_type)
      |> Ash.read!(tenant: socket.assigns.tenant.id)

    assign(socket, :destinations, destinations)
  end

  @impl true
  def handle_event("toggle_destination", %{"type" => type}, socket) do
    tenant_id = socket.assigns.tenant.id

    # Check if exists
    existing = Enum.find(socket.assigns.destinations, &(&1.destination_type == type))

    result =
      if existing do
        # Toggle
        Ash.update(existing, %{enabled: not existing.enabled},
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      else
        # Create enabled
        Platform.create_destination(
          %{
            tenant_id: tenant_id,
            destination_type: type,
            enabled: true,
            config: %{}
          },
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      end

    case result do
      {:ok, _} ->
        {:noreply, load_destinations(socket)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to update destination")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-4xl mx-auto px-4 py-8">
      <div class="mb-8">
        <h1 class="text-3xl font-bold text-slate-900">Export Destinations</h1>
        <p class="mt-2 text-slate-600">
          Configure where processed accounting entries are sent.
        </p>
      </div>

      <div class="bg-white rounded-lg border border-slate-200 divide-y divide-slate-200">
        <%= for {label, type} <- available_destinations() do %>
          <% existing = Enum.find(@destinations, &(&1.destination_type == type)) %>
          <% enabled = existing && existing.enabled %>

          <div class="p-6 flex items-center justify-between">
            <div>
              <h3 class="text-lg font-medium text-slate-900">{label}</h3>
              <p class="text-sm text-slate-500">
                Identifier: <code class="bg-slate-100 px-1 rounded">{type}</code>
              </p>
            </div>

            <div class="flex items-center gap-4">
              <button
                phx-click="toggle_destination"
                phx-value-type={type}
                class={[
                  "relative inline-flex h-6 w-11 flex-shrink-0 cursor-pointer rounded-full border-2 border-transparent transition-colors duration-200 ease-in-out focus:outline-none focus:ring-2 focus:ring-blue-600 focus:ring-offset-2",
                  if(enabled, do: "bg-blue-600", else: "bg-slate-200")
                ]}
                role="switch"
                aria-checked={to_string(enabled)}
              >
                <span class="sr-only">Use setting</span>
                <span
                  aria-hidden="true"
                  class={[
                    "pointer-events-none inline-block h-5 w-5 transform rounded-full bg-white shadow ring-0 transition duration-200 ease-in-out",
                    if(enabled, do: "translate-x-5", else: "translate-x-0")
                  ]}
                >
                </span>
              </button>
            </div>
          </div>
        <% end %>
      </div>
    </div>
    """
  end
end
