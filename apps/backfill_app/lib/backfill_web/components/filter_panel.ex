# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.FilterPanel do
  @moduledoc """
  Collapsible wrapper for page filter and report control bars.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  import BackfillWeb.CoreComponents, only: [icon: 1]

  attr(:id, :string, required: true)
  attr(:label, :string, default: "Filters")
  attr(:active_count, :integer, default: 0)

  slot(:inner_block, required: true)

  def filter_panel(assigns) do
    ~H"""
    <div class="bg-base-100 border-b border-neutral" id={@id}>
      <button
        type="button"
        phx-click={JS.toggle(to: "##{@id}-body")}
        class="md:hidden flex items-center gap-2 w-full px-4 py-2.5 text-sm text-base-content/70 hover:text-base-content hover:bg-base-200/50 transition-colors"
        aria-controls={"#{@id}-body"}
      >
        <.icon name="hero-funnel" class="size-4" />
        <span>{@label}</span>
        <span :if={@active_count > 0} class="badge badge-primary badge-sm">
          {@active_count}
        </span>
        <.icon name="hero-chevron-down" class="ml-auto size-4 text-base-content/50" />
      </button>

      <div id={"#{@id}-body"} class="hidden px-4 py-3 md:block md:px-6 md:py-4">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
