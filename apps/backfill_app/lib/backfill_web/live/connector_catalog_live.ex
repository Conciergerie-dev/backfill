# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorCatalogLive do
  @moduledoc "Registered native connectors available in the current release."
  use BackfillWeb, :live_view
  alias Backfill.Integrations.Catalog
  alias BackfillWeb.Components.ConnectorCard

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]

    if tenant_user && tenant_user.role == :admin do
      {:ok,
       assign(socket,
         current_page: :connectors_catalog,
         page_title: "Connector Catalog",
         connectors: Catalog.list_available_connectors()
       ), layout: false}
    else
      {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-7xl mx-auto px-4 py-8 space-y-6">
        <h1 id="connector-catalog-title" class="text-2xl font-semibold">Connector Catalog</h1>
        <p>Configure an available connector to import records into Backfill.</p>
        <div id="connector-catalog" class="grid gap-6 md:grid-cols-2 lg:grid-cols-3">
          <ConnectorCard.connector_card :for={connector <- @connectors} connector={connector} />
        </div>
        <p :if={@connectors == []} id="connector-catalog-empty">No connectors are configured in this release.</p>
      </div>
    </Layouts.app>
    """
  end
end
