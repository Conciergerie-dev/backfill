# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.Reports.DimensionFilter do
  @moduledoc """
  Dimension filter dropdowns (Class / Location) for financial reports.

  Renders `SearchableSelect` LiveComponents styled consistently with the
  other report controls (Report Period, Compare To).  The parent LiveView
  owns all state — selections arrive via `handle_info` callbacks.
  """
  use Phoenix.Component

  alias BackfillWeb.Components.SearchableSelect

  attr(:classes, :list, default: [])
  attr(:locations, :list, default: [])
  attr(:selected_class, :string, default: nil)
  attr(:selected_location, :string, default: nil)
  attr(:on_class_select, :string, default: "dimension_class_selected")
  attr(:on_location_select, :string, default: "dimension_location_selected")

  def dimension_filter(assigns) do
    class_options = build_options(assigns.classes, "All Classes")
    location_options = build_options(assigns.locations, "All Locations")

    assigns =
      assigns
      |> assign(:class_options, class_options)
      |> assign(:location_options, location_options)
      |> assign(:class_value, assigns.selected_class || "")
      |> assign(:location_value, assigns.selected_location || "")

    ~H"""
    <%= if @classes != [] do %>
      <div class="min-w-[180px]">
        <label class="block text-xs font-medium text-base-content/60 mb-1">Class</label>
        <.live_component
          module={SearchableSelect}
          id="dimension-class-select"
          name="dimension_class"
          value={@class_value}
          options={@class_options}
          placeholder="Search classes..."
          on_select={@on_class_select}
          allow_clear={false}
        />
      </div>
    <% end %>
    <%= if @locations != [] do %>
      <div class="min-w-[180px]">
        <label class="block text-xs font-medium text-base-content/60 mb-1">Location</label>
        <.live_component
          module={SearchableSelect}
          id="dimension-location-select"
          name="dimension_location"
          value={@location_value}
          options={@location_options}
          placeholder="Search locations..."
          on_select={@on_location_select}
          allow_clear={false}
        />
      </div>
    <% end %>
    """
  end

  defp build_options(items, all_label) do
    all_option = %{id: "", name: all_label}
    item_options = Enum.map(items, fn item -> %{id: item.name, name: item.name} end)
    [all_option | item_options]
  end
end
