# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.DocumentDimensions do
  @moduledoc "Header class and location selectors for document editors."
  use Phoenix.Component

  alias BackfillWeb.Components.SearchableSelect

  attr(:classes, :list, required: true)
  attr(:locations, :list, required: true)
  attr(:dimension_class, :any, required: true)
  attr(:dimension_location, :any, required: true)

  def panel(assigns) do
    ~H"""
    <div :if={@classes != [] or @locations != []} class="bg-base-200/30 rounded-lg border border-neutral p-4">
      <h3 class="text-sm font-medium text-base-content mb-4">Dimensions</h3>
      <.fields classes={@classes} locations={@locations} dimension_class={@dimension_class} dimension_location={@dimension_location} />
    </div>
    """
  end

  attr(:classes, :list, required: true)
  attr(:locations, :list, required: true)
  attr(:dimension_class, :any, required: true)
  attr(:dimension_location, :any, required: true)

  def fields(assigns) do
    ~H"""
    <div class="grid grid-cols-2 gap-4">
      <%= if @classes != [] do %>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">Class</label>
          <.live_component
            module={SearchableSelect}
            id="header-class-select"
            name="dimension_class"
            value={@dimension_class}
            options={Enum.map(@classes, &%{id: &1.name, name: &1.name})}
            placeholder="Select class..."
            on_select="header_class_selected"
          />
        </div>
      <% end %>
      <%= if @locations != [] do %>
        <div>
          <label class="block text-sm font-medium text-base-content/70 mb-1">
            Location
          </label>
          <.live_component
            module={SearchableSelect}
            id="header-location-select"
            name="dimension_location"
            value={@dimension_location}
            options={Enum.map(@locations, &%{id: &1.name, name: &1.name})}
            placeholder="Select location..."
            on_select="header_location_selected"
          />
        </div>
      <% end %>
    </div>
    """
  end
end
