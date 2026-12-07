# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorLive do
  @moduledoc "Configured native import connections and manual sync controls."
  use BackfillWeb, :live_view

  alias Backfill.Connectors.{Connections, Imports, Streams}
  alias Backfill.Integrations.Catalog

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]

    socket =
      socket
      |> assign(
        current_page: :connectors,
        page_title: "Connectors",
        empty?: true,
        is_admin: tenant_user && tenant_user.role == :admin
      )
      |> stream(:connections, [])

    {:ok, if(connected?(socket), do: load_connections(socket), else: socket), layout: false}
  end

  @impl true
  def handle_event("run_stream", %{"id" => id, "stream" => stream}, socket) do
    case Imports.enqueue(socket.assigns.selected_tenant.id, id, stream,
           actor: socket.assigns.actor
         ) do
      {:ok, _job, _worker} ->
        {:noreply, put_flash(socket, :info, "Import queued")}

      {:error, _reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Unable to start this import. Check connection settings and permissions."
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-7xl mx-auto px-4 py-8 space-y-6">
        <div class="flex justify-between items-center">
          <h1 id="connectors-title" class="text-2xl font-semibold">Connectors</h1>
          <.link :if={@is_admin} navigate={~p"/connectors/catalog"} class="btn btn-primary">Add connector</.link>
        </div>
        <p :if={@empty?} id="connectors-empty">No connectors configured.</p>
        <div id="connections" phx-update="stream" class="space-y-4">
          <section :for={{dom_id, connection} <- @streams.connections} id={dom_id} class="border border-base-300 rounded-lg p-5 space-y-3">
            <div class="flex justify-between">
              <div><h2 class="font-semibold">{connection.label}</h2><p class="text-sm text-base-content/60">{connection.name}</p></div>
              <span>{if connection.enabled, do: "Enabled", else: "Disabled"}</span>
            </div>
            <p :if={connection.last_sync_error} class="text-sm text-error">{connection.last_sync_error}</p>
            <div class="flex flex-wrap gap-2">
              <.link :if={@is_admin} navigate={~p"/connectors/#{connection.id}/edit"} class="btn btn-sm btn-outline">Settings</.link>
              <.link navigate={~p"/connectors/diagnostics/#{connection.id}"} class="btn btn-sm btn-outline">Import history</.link>
              <button :for={stream <- connection.import_streams} :if={@is_admin && connection.enabled && stream.enabled?} type="button" phx-click="run_stream" phx-value-id={connection.id} phx-value-stream={stream.key} id={"run-#{connection.id}-#{stream.key}"} class="btn btn-sm">Import {stream.label}</button>
            </div>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp load_connections(socket) do
    case Connections.list(socket.assigns.selected_tenant.id, actor: socket.assigns.actor) do
      {:ok, connections} ->
        rows = Enum.map(connections, &connection_row/1)

        socket |> assign(:empty?, rows == []) |> stream(:connections, rows, reset: true)

      {:error, _reason} ->
        put_flash(socket, :error, "Unable to load connector connections.")
    end
  end

  defp connection_row(connection) do
    connector = Catalog.get_connector(connection.connector)

    streams =
      Enum.map(Streams.available_streams(connection.connector), fn stream ->
        %{
          key: stream.key,
          label: stream.label,
          enabled?:
            Map.get(
              Map.get(connection.sync_settings, stream.key, %{}),
              "enabled",
              stream.default_enabled?
            )
        }
      end)

    %{
      id: connection.id,
      label: connection.label,
      name: if(connector, do: connector.name, else: connection.connector),
      enabled: connection.enabled,
      last_sync_error: connection.last_sync_error,
      import_streams: streams
    }
  end
end
