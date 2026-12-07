# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorDiagnosticsLive do
  @moduledoc "Durable native import history for a tenant connection."
  use BackfillWeb, :live_view

  alias Backfill.Connectors.Connections
  alias Backfill.Domains.Import

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(
        current_page: :connectors,
        page_title: "Import history",
        connection: nil,
        empty?: true,
        error: nil
      )
      |> stream(:imports, [])

    {:ok, socket, layout: false}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    if connected?(socket) do
      tenant_id = socket.assigns.selected_tenant.id
      actor = socket.assigns.actor

      with {:ok, connection} <- Connections.get(tenant_id, id, actor: actor),
           {:ok, jobs} <-
             Import.list_imports_by_connection(connection.connector, connection.connection_id,
               tenant: tenant_id,
               actor: actor,
               query: [sort: [inserted_at: :desc], limit: 50]
             ) do
        {:noreply,
         socket
         |> assign(connection: connection, empty?: jobs == [], error: nil)
         |> stream(:imports, jobs, reset: true)}
      else
        _error -> {:noreply, assign(socket, :error, "Connection history is unavailable.")}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-5xl mx-auto px-4 py-8 space-y-6">
        <.link navigate={~p"/connectors"} class="link">Back to connectors</.link>
        <h1 id="connector-diagnostics-title" class="text-2xl font-semibold">Import history{if @connection, do: " — #{@connection.label}"}</h1>
        <p :if={@error} id="connector-history-error" role="alert">{@error}</p>
        <p :if={@empty? && !@error} id="connector-history-empty">No imports yet.</p>
        <div id="connector-imports" phx-update="stream" class="space-y-3">
          <article :for={{dom_id, job} <- @streams.imports} id={dom_id} class="border border-base-300 rounded p-4">
            <p class="font-semibold">{job.stream} — {job.status}</p>
            <p class="text-sm">Imported: {job.items_imported || 0}; skipped: {job.items_skipped || 0}; failed: {job.items_failed || 0}</p>
            <p :if={job.last_error} class="text-sm text-error">{job.last_error}</p>
            <details :if={Map.has_key?(job.config_snapshot || %{}, "nativePages")}>
              <summary class="cursor-pointer text-sm">Source outcomes</summary>
              <pre class="text-xs overflow-auto mt-2">{Jason.encode!(job.config_snapshot["nativePages"], pretty: true)}</pre>
            </details>
          </article>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
