# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.InboxPane do
  @moduledoc """
  Reusable inbox-style split-pane component for list + detail views.

  Provides a consistent email-client layout with:
  - Fixed-width left pane (w-80) for list with header, filters, and items
  - Flexible right pane (flex-1) for detail view, new form, or empty state
  - Keyboard navigation support (j/k, arrows, Enter, Escape)
  - Search toggle mode

  ## Usage

      <InboxPane.inbox_pane
        title="Invoices"
        selected_id={@selected_id}
        total_count={@total_count}
        show_search={@show_search}
        search={@search}
        mode={@mode}
        empty_icon="hero-document-currency-dollar"
      >
        <:filters>
          <select name="status">...</select>
        </:filters>

        <:list>
          <%= for invoice <- @invoices do %>
            <.invoice_row invoice={invoice} selected={@selected_id == invoice.id} />
          <% end %>
        </:list>

        <:new_form>
          <.live_component module={InvoiceForm} ... />
        </:new_form>

        <:detail>
          <RecordPage.record_page ... />
        </:detail>
      </InboxPane.inbox_pane>
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  # ============================================================================
  # Main Inbox Pane Component
  # ============================================================================

  @doc """
  Renders a split-pane inbox layout with list on left, detail on right.
  """
  attr(:title, :string, required: true, doc: "Page title")
  attr(:selected_id, :string, default: nil, doc: "Currently selected item ID")
  attr(:total_count, :integer, default: 0, doc: "Total number of items for display")
  attr(:show_search, :boolean, default: false, doc: "Whether search box is showing")
  attr(:search, :string, default: "", doc: "Current search value")
  attr(:mode, :atom, default: :list, doc: "Current mode - :list, :new, or :detail")
  attr(:empty_icon, :string, default: "hero-inbox", doc: "Heroicon name for empty state")
  attr(:empty_title, :string, default: "Select an item", doc: "Empty state title")

  attr(:empty_subtitle, :string,
    default: "Use j/k or arrow keys to navigate",
    doc: "Empty state subtitle"
  )

  attr(:show_shortcuts, :boolean, default: false, doc: "Whether to show keyboard shortcuts modal")
  attr(:list_empty_icon, :string, default: "hero-inbox", doc: "Icon for empty list state")
  attr(:list_empty_title, :string, default: "No items found", doc: "Title for empty list state")

  attr(:list_empty_subtitle, :string,
    default: "Try adjusting your filters",
    doc: "Subtitle for empty list state"
  )

  slot(:filters, doc: "Filter controls (dropdowns, saved views)")
  slot(:list, required: true, doc: "List items - caller handles iteration")
  slot(:detail_header, doc: "Header content for detail pane (e.g., search toolbar)")
  slot(:new_form, doc: "New item form - shown in detail pane when mode is :new")
  slot(:detail, doc: "Detail view content - shown when selected_id is set")
  slot(:empty_detail, doc: "Custom empty state for detail pane")

  def inbox_pane(assigns) do
    ~H"""
    <div class="flex h-full min-h-0 bg-base-100" phx-window-keydown="inbox_keydown">
      <%!-- Keyboard Shortcuts Modal --%>
      <%= if @show_shortcuts do %>
        <.shortcuts_modal />
      <% end %>

      <%!-- List Pane --%>
      <div class="w-80 h-full min-h-0 flex-shrink-0 border-r border-neutral bg-base-100 flex flex-col">
        <%!-- Header --%>
        <div class="px-4 py-3 border-b border-neutral bg-base-200/50">
          <%= if @show_search do %>
            <div class="flex items-center gap-2">
              <button
                type="button"
                phx-click="toggle_search"
                class="p-1 text-base-content/60 hover:text-base-content rounded"
              >
                <.icon name="hero-arrow-left" class="size-5" />
              </button>
              <form phx-change="filter_change" phx-submit="filter_change" class="flex-1">
                <input
                  type="text"
                  name="search"
                  value={@search}
                  placeholder="Search..."
                  phx-debounce="300"
                  autofocus
                  class="w-full px-3 py-1.5 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary focus:outline-none"
                />
              </form>
            </div>
          <% else %>
            <div class="flex items-center justify-between">
              <h2 class="text-lg font-semibold text-base-content">{@title}</h2>
              <div class="flex items-center gap-1">
                <button
                  type="button"
                  phx-click="start_new"
                  class="p-1.5 text-base-content/60 hover:text-base-content hover:bg-base-300 rounded transition-colors"
                  title="Create new"
                >
                  <.icon name="hero-plus" class="size-5" />
                </button>
                <button
                  type="button"
                  phx-click="toggle_search"
                  class="p-1.5 text-base-content/60 hover:text-base-content hover:bg-base-300 rounded transition-colors"
                  title="Search"
                >
                  <.icon name="hero-magnifying-glass" class="size-5" />
                </button>
              </div>
            </div>
          <% end %>
        </div>

        <%!-- Filters --%>
        <%= if @filters != [] do %>
          <div class="px-4 py-3 border-b border-neutral overflow-visible">
            {render_slot(@filters)}
          </div>
        <% end %>

        <%!-- List --%>
        <div id="inbox-list" phx-hook="StableScroll" class="flex-1 min-h-0 overflow-y-auto">
          <%= if @total_count == 0 do %>
            <div class="flex flex-col items-center justify-center h-full text-center p-6">
              <.icon name={@list_empty_icon} class="size-12 text-base-content/20 mb-3" />
              <p class="text-base-content/60">{@list_empty_title}</p>
              <p class="text-sm text-base-content/40">{@list_empty_subtitle}</p>
            </div>
          <% else %>
            {render_slot(@list)}
          <% end %>
        </div>
      </div>

      <%!-- Detail Pane --%>
      <div class="flex-1 h-full overflow-hidden bg-base-100 flex flex-col">
        <%!-- Detail Header (e.g., search toolbar) --%>
        <%= if @detail_header != [] do %>
          {render_slot(@detail_header)}
        <% end %>
        <%= cond do %>
          <% @mode == :new && @new_form != [] -> %>
            {render_slot(@new_form)}
          <% @selected_id && @detail != [] -> %>
            {render_slot(@detail)}
          <% @empty_detail != [] -> %>
            {render_slot(@empty_detail)}
          <% true -> %>
            <div class="flex flex-col items-center justify-center h-full text-center p-6">
              <.icon name={@empty_icon} class="size-16 text-base-content/20 mb-4" />
              <p class="text-base-content/60">{@empty_title}</p>
              <p class="text-sm text-base-content/40 mt-2">{@empty_subtitle}</p>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Keyboard Shortcuts Modal
  # ============================================================================

  defp shortcuts_modal(assigns) do
    ~H"""
    <div class="fixed inset-0 z-50 flex items-center justify-center bg-base-300/50" phx-click="toggle_shortcuts">
      <div class="bg-base-100 rounded-lg shadow-xl p-6 max-w-md w-full mx-4" phx-click-away="toggle_shortcuts">
        <div class="flex items-center justify-between mb-4">
          <h3 class="text-lg font-semibold">Keyboard Shortcuts</h3>
          <button type="button" phx-click="toggle_shortcuts" class="text-base-content/60 hover:text-base-content">
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>
        <div class="space-y-3 text-sm">
          <div class="font-medium text-base-content/60 uppercase text-xs">Navigation</div>
          <div class="grid grid-cols-2 gap-2">
            <div><kbd class="kbd kbd-sm">↑</kbd> / <kbd class="kbd kbd-sm">k</kbd></div>
            <div>Previous item</div>
            <div><kbd class="kbd kbd-sm">↓</kbd> / <kbd class="kbd kbd-sm">j</kbd></div>
            <div>Next item</div>
            <div><kbd class="kbd kbd-sm">Enter</kbd></div>
            <div>Select item</div>
            <div><kbd class="kbd kbd-sm">Esc</kbd></div>
            <div>Clear selection</div>
            <div><kbd class="kbd kbd-sm">?</kbd></div>
            <div>Toggle this help</div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # List Item Row Component
  # ============================================================================

  @doc """
  Base row component for list items with selection styling.
  Wrap your entity-specific content inside this component.

  ## Example

      <InboxPane.list_row id={"invoice-\#{invoice.id}"} selected={@selected} phx-click="select" phx-value-id={invoice.id}>
        <p class="font-medium">{invoice.document_number}</p>
        <p class="text-sm text-base-content/60">{format_amount(invoice.total)}</p>
        <:badge>
          <.status_badge status={invoice.status} />
        </:badge>
      </InboxPane.list_row>
  """
  attr(:id, :string, required: true, doc: "DOM ID for the row")
  attr(:selected, :boolean, default: false, doc: "Whether this row is selected")
  attr(:rest, :global, include: ~w(phx-click phx-value-id))

  slot(:inner_block, required: true, doc: "Main row content")
  slot(:badge, doc: "Optional badge/status indicator")

  def list_row(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex items-start gap-3 px-4 py-3 border-b border-neutral cursor-pointer transition-colors",
        @selected && "bg-primary/10 border-l-2 border-l-primary",
        !@selected && "hover:bg-base-200/50"
      ]}
      {@rest}
    >
      <div class="flex-1 min-w-0">
        {render_slot(@inner_block)}
      </div>
      <%= if @badge != [] do %>
        <div class="flex-shrink-0">
          {render_slot(@badge)}
        </div>
      <% end %>
    </div>
    """
  end
end
