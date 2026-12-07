# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.Layout do
  @moduledoc """
  Top-level layout component orchestrating all list view pieces.

  Provides the Ledger Explorer-style layout with:
  - Header with title, grouping/sort controls, column picker, and actions
  - Filter bar
  - Full-width table that shrinks to half when detail is open
  - Detail pane on the right
  - Bulk action bar at the bottom

  ## Usage

      <Layout.list_page_layout
        title="Invoices"
        total_count={@total_count}
        selected_count={MapSet.size(@selected_ids)}
      >
        <:header_actions>
          <.link patch={~p"/invoices/new"} class="btn btn-primary btn-sm">
            New Invoice
          </.link>
        </:header_actions>

        <:toolbar>
          <GroupingSortPopover.grouping_sort_buttons ... />
          <ColumnPicker.column_picker ... />
        </:toolbar>

        <:filters>
          <TableFilters.table_filters ... />
        </:filters>

        <:table>
          <DataTable.data_table ... />
        </:table>

        <:detail>
          <DetailPane.detail_pane ...>
            <RecordPage.record_page ... />
          </DetailPane.detail_pane>
        </:detail>

        <:bulk_actions>
          <BulkActionBar.bulk_action_bar ... />
        </:bulk_actions>
      </Layout.list_page_layout>
  """
  use Phoenix.Component

  alias BackfillWeb.Components.ListPage.BulkActionBar
  alias BackfillWeb.Components.ListPage.ColumnPicker
  alias BackfillWeb.Components.ListPage.GroupingSortPopover
  alias BackfillWeb.Components.ListPage.SavedViews
  alias Phoenix.LiveView.JS
  import BackfillWeb.CoreComponents, only: [icon: 1]

  attr(:type, :string, required: true)
  attr(:id, :string, default: nil)

  def assistant_context(assigns) do
    ~H"""
    <div id="assistant-page-context" phx-hook="AssistantContext" data-assistant-context data-type={@type} data-id={@id || ""}></div>
    """
  end

  attr(:path, :string, required: true)

  def import_job_filter_banner(assigns) do
    ~H"""
    <div class="mb-3 flex items-center gap-2 rounded-lg border border-neutral bg-base-200 px-3 py-2 text-sm text-base-content/70">
      <.icon name="hero-funnel-solid" class="size-4 shrink-0 text-primary" />
      <span>Filtered to import job records</span>
      <.link navigate={@path} class="ml-auto btn btn-outline btn-xs">Clear filter</.link>
    </div>
    """
  end

  attr(:patch, :string, default: nil)
  attr(:navigate, :string, default: nil)
  attr(:label, :string, required: true)

  def new_record_link(assigns) do
    ~H"""
    <.link patch={@patch} navigate={@navigate} class="btn btn-primary btn-sm gap-2">
      <.icon name="hero-plus" class="size-4" />
      <span class="hidden sm:inline">{@label}</span>
    </.link>
    """
  end

  # ============================================================================
  # List Page Layout Component
  # ============================================================================

  @doc """
  Renders the complete list page layout.
  """
  attr(:title, :string, required: true, doc: "Page title")
  attr(:total_count, :integer, default: 0, doc: "Total number of records")
  attr(:selected_count, :integer, default: 0, doc: "Number of selected records")
  attr(:show_detail, :boolean, default: false, doc: "Whether detail pane is shown")
  attr(:page, :integer, default: 1, doc: "Current page number")
  attr(:total_pages, :integer, default: 1, doc: "Total number of pages")
  attr(:per_page, :integer, default: 50, doc: "Records per page")
  attr(:show_pagination, :boolean, default: true, doc: "Whether to show pagination")
  attr(:record_name, :string, default: "records", doc: "Name of records for pagination display")

  slot(:primary_action, doc: "Primary action button, always visible (e.g., + New Invoice)")
  slot(:secondary_action, doc: "Secondary action button, always visible (e.g., Scan)")
  slot(:header_actions, doc: "Additional actions — inline on desktop, overflow menu on mobile")
  slot(:title_tabs, doc: "Tabs rendered directly under the title (status filters, etc.)")
  slot(:toolbar, doc: "Toolbar controls (grouping, sorting, columns)")
  slot(:filters, doc: "Filter bar content")
  slot(:table, required: true, doc: "Main data table")
  slot(:detail, doc: "Detail pane content")
  attr(:actions, :list, default: [], doc: "Configured actions for the standard bulk action bar")

  slot(:bulk_actions, doc: "Bulk action bar")

  def list_page_layout(assigns) do
    ~H"""
    <div
      class="h-full flex flex-col bg-base-200"
      id="list-page-layout"
      phx-hook="DownloadUrl"
    >
      <div
        id="list-page-hotkeys"
        class="hidden"
        aria-hidden="true"
        phx-hook="ListPageHotkeys"
        data-detail-open={if(@show_detail, do: "true", else: "false")}
      />
      <%!-- Header --%>
      <div class="px-4 py-3 sm:px-6 sm:py-4 bg-base-100 border-b border-neutral">
        <div class="flex items-center justify-between gap-2 sm:gap-4">
          <h1 class="text-xl font-semibold text-base-content">{@title}</h1>

          <div class="flex items-center gap-2 sm:gap-3 relative">
            <%!-- Toolbar + additional actions: inline on md+, overflow panel on smaller screens --%>
            <%= if @toolbar != [] or @header_actions != [] do %>
              <button
                type="button"
                phx-click={JS.toggle(to: "#list-page-supplemental-actions")}
                class="btn btn-ghost btn-sm btn-square md:hidden"
                aria-label="More actions"
              >
                <.icon name="hero-ellipsis-vertical" class="size-5" />
              </button>

              <div
                id="list-page-supplemental-actions"
                class="hidden absolute right-0 top-full z-50 mt-2 w-56 rounded-xl border border-neutral bg-base-100 p-3 shadow-lg md:static md:mt-0 md:flex md:w-auto md:items-center md:gap-2 md:rounded-none md:border-0 md:bg-transparent md:p-0 md:shadow-none"
              >
                <div class="flex flex-col gap-2 md:flex-row md:items-center md:gap-2">
                  <%= if @toolbar != [] do %>
                    {render_slot(@toolbar)}
                  <% end %>

                  <%= if @header_actions != [] do %>
                    {render_slot(@header_actions)}
                  <% end %>
                </div>
              </div>
            <% end %>

            <%!-- Secondary action: always visible (e.g., Scan) --%>
            <%= if @secondary_action != [] do %>
              {render_slot(@secondary_action)}
            <% end %>

            <%!-- Primary action: always visible --%>
            <%= if @primary_action != [] do %>
              {render_slot(@primary_action)}
            <% end %>
          </div>
        </div>

        <%!-- Title tabs (status filters, etc.) --%>
        <%= if @title_tabs != [] do %>
          <div class="mt-3">
            {render_slot(@title_tabs)}
          </div>
        <% end %>
      </div>

      <%!-- Filters --%>
      <%= if @filters != [] do %>
        {render_slot(@filters)}
      <% end %>

      <%!-- Content: Table + Detail --%>
      <div class="flex-1 flex overflow-hidden relative">
        <%!-- Table --%>
        {render_slot(@table)}

        <%!-- Detail Pane --%>
        <%= if @show_detail && @detail != [] do %>
          {render_slot(@detail)}
        <% end %>
      </div>

      <%!-- Pagination --%>
      <%= if @show_pagination do %>
        <.pagination
          page={@page}
          total_pages={@total_pages}
          per_page={@per_page}
          total_count={@total_count}
          record_name={@record_name}
        />
      <% end %>

      <%!-- Bulk Actions --%>
      <BulkActionBar.bulk_action_bar :if={@actions != []} selected_count={@selected_count} actions={@actions} />
      <%= if @bulk_actions != [] do %>
        {render_slot(@bulk_actions)}
      <% end %>
    </div>
    """
  end

  # ============================================================================
  # Pagination Component
  # ============================================================================

  attr(:page, :integer, required: true)
  attr(:total_pages, :integer, required: true)
  attr(:per_page, :integer, default: 50)
  attr(:total_count, :integer, default: 0)
  attr(:record_name, :string, default: "records")
  attr(:prev_event, :string, default: "prev_page")
  attr(:next_event, :string, default: "next_page")
  attr(:id, :string, default: "list-page-pagination")

  def pagination(assigns) do
    start_record = (assigns.page - 1) * assigns.per_page + 1
    end_record = min(assigns.page * assigns.per_page, assigns.total_count)

    assigns =
      assigns
      |> assign(:start_record, start_record)
      |> assign(:end_record, end_record)

    ~H"""
    <div
      id={@id}
      class="px-4 py-3 border-t border-neutral flex flex-wrap items-center justify-end gap-x-3 gap-y-2 bg-base-100"
    >
      <span class="text-sm text-base-content/60 hidden sm:inline">
        Viewing {@start_record}–{@end_record} of {@total_count} {@record_name}
      </span>
      <span class="text-sm text-base-content/60 sm:hidden">
        {@start_record}–{@end_record} / {@total_count}
      </span>

      <div class="flex items-center gap-1">
        <button
          type="button"
          phx-click={@prev_event}
          disabled={@page == 1}
          class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-l-full disabled:opacity-50 disabled:cursor-not-allowed"
        >
          Previous
        </button>
        <button
          type="button"
          phx-click={@next_event}
          disabled={@page >= @total_pages}
          class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-r-full disabled:opacity-50 disabled:cursor-not-allowed"
        >
          Next
        </button>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Compact Header Variant
  # ============================================================================

  @doc """
  A more compact header variant for smaller viewports.
  """
  attr(:title, :string, required: true)
  attr(:total_count, :integer, default: 0)

  slot(:actions)
  slot(:toolbar)

  def compact_header(assigns) do
    ~H"""
    <div class="px-4 py-3 bg-base-100 border-b border-neutral">
      <div class="flex items-center justify-between gap-2">
        <div class="flex items-center gap-2 min-w-0">
          <h1 class="text-lg font-semibold text-base-content truncate">{@title}</h1>
          <span class="badge badge-ghost badge-sm">{@total_count}</span>
        </div>

        <div class="flex items-center gap-2">
          <%= if @toolbar != [] do %>
            {render_slot(@toolbar)}
          <% end %>
          <%= if @actions != [] do %>
            {render_slot(@actions)}
          <% end %>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Empty State
  # ============================================================================

  @doc """
  Full-page empty state for when there are no records.
  """
  attr(:icon, :string, default: "hero-inbox", doc: "Heroicon name")
  attr(:title, :string, default: "No records yet", doc: "Empty state title")
  attr(:subtitle, :string, default: nil, doc: "Empty state subtitle")

  slot(:actions, doc: "Call to action buttons")

  def empty_state(assigns) do
    ~H"""
    <div class="flex-1 flex flex-col items-center justify-center text-center p-8">
      <.icon name={@icon} class="size-20 text-base-content/10 mb-6" />
      <h2 class="text-xl font-semibold text-base-content mb-2">{@title}</h2>
      <%= if @subtitle do %>
        <p class="text-base-content/60 mb-6 max-w-md">{@subtitle}</p>
      <% end %>
      <%= if @actions != [] do %>
        <div class="flex items-center gap-3">
          {render_slot(@actions)}
        </div>
      <% end %>
    </div>
    """
  end

  attr(:config, :atom, required: true)
  attr(:columns, :list, required: true)
  attr(:visible_columns, :list, required: true)
  attr(:group_by, :any, required: true)
  attr(:sort_field, :any, required: true)
  attr(:sort_dir, :any, required: true)
  attr(:export, :boolean, default: true)

  attr(:scope, :atom, default: nil)
  attr(:saved_views, :list, default: [])
  attr(:selected_view_id, :string, default: nil)
  attr(:show_save_modal, :boolean, default: false)

  def list_toolbar(assigns) do
    ~H"""
    <button
      :if={@export}
      phx-click="export_csv"
      class="btn btn-ghost btn-sm gap-1"
      title="Export filtered list to CSV"
    >
      <.icon name="hero-arrow-down-tray" class="size-4" /> Export
    </button>
    <GroupingSortPopover.grouping_sort_buttons
      group_by={@group_by}
      group_options={@config.group_options()}
      sort_field={@sort_field}
      sort_dir={@sort_dir}
      sort_options={@config.sort_options()}
    />
    <ColumnPicker.column_picker
      columns={@columns}
      visible_columns={@visible_columns}
    />
    <SavedViews.saved_view_selector :if={@scope} scope={@scope} saved_views={@saved_views} selected_view_id={@selected_view_id} show_save_modal={@show_save_modal} />
    """
  end
end
