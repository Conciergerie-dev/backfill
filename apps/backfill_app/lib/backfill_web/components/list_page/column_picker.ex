# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.ColumnPicker do
  @moduledoc """
  Dropdown to toggle column visibility for data tables.

  Provides a checkbox list of columns with options to show all
  or reset to default visibility.

  ## Usage

      <ColumnPicker.column_picker
        columns={@all_columns}
        visible_columns={@visible_column_ids}
      />
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  # ============================================================================
  # Column Picker Component
  # ============================================================================

  @doc """
  Renders a dropdown for column visibility control.
  """
  attr(:id, :string, default: "column-picker", doc: "Unique ID for the picker")

  attr(:columns, :list,
    required: true,
    doc: "All column definitions with id, label, default_visible"
  )

  attr(:visible_columns, :list, required: true, doc: "List of currently visible column IDs")
  attr(:toggle_event, :string, default: "toggle_column", doc: "Event for toggling a column")
  attr(:show_all_event, :string, default: "show_all_columns", doc: "Event to show all columns")
  attr(:reset_event, :string, default: "reset_columns", doc: "Event to reset to defaults")

  def column_picker(assigns) do
    visible_count = length(assigns.visible_columns)
    total_count = length(assigns.columns)

    assigns =
      assigns
      |> assign(:visible_count, visible_count)
      |> assign(:total_count, total_count)

    ~H"""
    <div class="dropdown dropdown-end" id={@id}>
      <label tabindex="0" class="btn btn-ghost btn-sm gap-2">
        <.icon name="hero-view-columns" class="size-4" />
        <span>Columns</span>
        <span class="badge badge-ghost badge-sm">{@visible_count}/{@total_count}</span>
        <.icon name="hero-chevron-down" class="size-3" />
      </label>
      <div tabindex="0" class="dropdown-content mt-2 p-3 shadow-lg bg-base-100 rounded-box w-64 z-20 border border-neutral">
        <div class="flex items-center justify-between mb-3 pb-2 border-b border-neutral">
          <span class="text-xs font-semibold text-base-content/70 uppercase tracking-wider">
            Visible Columns
          </span>
          <div class="flex gap-1">
            <button
              type="button"
              phx-click={@show_all_event}
              class="btn btn-ghost btn-xs"
              title="Show all columns"
            >
              All
            </button>
            <button
              type="button"
              phx-click={@reset_event}
              class="btn btn-ghost btn-xs"
              title="Reset to defaults"
            >
              Reset
            </button>
          </div>
        </div>

        <div class="space-y-1 max-h-64 overflow-y-auto">
          <%= for col <- @columns do %>
            <label class="flex items-center gap-2 px-2 py-1.5 rounded hover:bg-base-200 cursor-pointer">
              <input
                type="checkbox"
                phx-click={@toggle_event}
                phx-value-column={col.id}
                checked={col.id in @visible_columns}
                class="checkbox checkbox-sm checkbox-primary"
              />
              <span class="text-sm flex-1">{col.label}</span>
              <%= if Map.get(col, :default_visible, true) do %>
                <span class="badge badge-ghost badge-xs">default</span>
              <% end %>
            </label>
          <% end %>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Inline Variant
  # ============================================================================

  @doc """
  An inline variant showing visible columns as removable chips.
  """
  attr(:columns, :list, required: true)
  attr(:visible_columns, :list, required: true)
  attr(:toggle_event, :string, default: "toggle_column")
  attr(:max_shown, :integer, default: 5, doc: "Max chips to show before overflow")

  def column_chips(assigns) do
    visible_cols =
      assigns.columns
      |> Enum.filter(fn col -> col.id in assigns.visible_columns end)

    shown_cols = Enum.take(visible_cols, assigns.max_shown)
    overflow_count = length(visible_cols) - length(shown_cols)

    assigns =
      assigns
      |> assign(:shown_cols, shown_cols)
      |> assign(:overflow_count, overflow_count)

    ~H"""
    <div class="flex flex-wrap items-center gap-1">
      <%= for col <- @shown_cols do %>
        <span class="inline-flex items-center gap-1 px-2 py-0.5 text-xs bg-base-200 rounded-full">
          {col.label}
          <button
            type="button"
            phx-click={@toggle_event}
            phx-value-column={col.id}
            class="hover:text-error"
          >
            <.icon name="hero-x-mark" class="size-3" />
          </button>
        </span>
      <% end %>
      <%= if @overflow_count > 0 do %>
        <span class="text-xs text-base-content/60">
          +{@overflow_count} more
        </span>
      <% end %>
    </div>
    """
  end
end
