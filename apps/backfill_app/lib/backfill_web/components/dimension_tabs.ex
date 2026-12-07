# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.DimensionTabs do
  @moduledoc """
  Shared tab bar for the consolidated Dimensions page.

  Renders Classes | Locations tabs using the same pill/segment
  control style as Ledger Explorer and Financial Reports.
  """
  use BackfillWeb, :html

  attr(:active_tab, :atom, required: true, values: [:classes, :locations])

  def dimension_tabs(assigns) do
    ~H"""
    <div class="inline-flex rounded-lg border border-neutral bg-base-200 p-1">
      <.tab_link label="Classes" href={~p"/dimensions"} active={@active_tab == :classes} />
      <.tab_link
        label="Locations"
        href={~p"/dimensions/locations"}
        active={@active_tab == :locations}
      />
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:href, :string, required: true)
  attr(:active, :boolean, required: true)

  defp tab_link(assigns) do
    ~H"""
    <.link
      navigate={@href}
      class={[
        "px-3 py-1.5 text-sm rounded-md transition-colors",
        @active && "bg-base-100 text-base-content shadow-sm",
        !@active && "text-base-content/70 hover:text-base-content"
      ]}
    >
      {@label}
    </.link>
    """
  end
end
