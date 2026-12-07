# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DestinationMappingsLive do
  @moduledoc """
  LiveView for configuring destination mappings.

  Note: Detailed mappings configuration is only available for certain destination types.
  """
  use BackfillWeb, :live_view

  require Ash.Query

  alias Backfill.Resources.TenantDestination

  @impl true
  def mount(%{"destination_id" => destination_id}, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]
    is_admin = tenant_user && tenant_user.role == :admin

    unless is_admin do
      {:ok, push_navigate(socket, to: "/")}
    else
      tenant = socket.assigns[:tenant] || socket.assigns[:selected_tenant]

      if connected?(socket) do
        case Ash.get(TenantDestination, destination_id, tenant: tenant.id) do
          {:ok, destination} ->
            {:ok,
             socket
             |> assign(:tenant, tenant)
             |> assign(:destination, destination)
             |> assign(
               :page_title,
               "Configure #{destination_label(destination.destination_type)}"
             )
             |> maybe_redirect_unsupported(destination.destination_type)}

          {:error, _} ->
            {:ok,
             socket
             |> put_flash(:error, "Destination not found")
             |> push_navigate(to: ~p"/destinations")}
        end
      else
        {:ok,
         socket
         |> assign(:tenant, tenant)
         |> assign(:destination, nil)
         |> assign(:page_title, "Configure Destination")}
      end
    end
  end

  defp destination_label("csv_export"), do: "CSV Export"
  defp destination_label(type), do: type

  defp maybe_redirect_unsupported(socket, _destination_type) do
    # Currently no destination types support detailed mappings configuration
    socket
    |> put_flash(:info, "No mappings configuration available for this destination type")
    |> push_navigate(to: ~p"/destinations")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-4xl mx-auto px-4 py-8">
      <p>Redirecting...</p>
    </div>
    """
  end
end
