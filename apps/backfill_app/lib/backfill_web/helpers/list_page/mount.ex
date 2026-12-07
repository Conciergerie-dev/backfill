# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.Mount do
  @moduledoc """
  Shared mount initialization for canonical list page LiveViews.

  Sets all common assigns that every list page needs, reducing ~40 lines
  of duplicated assign calls per LiveView to a single function call.

  ## Usage

      def mount(_params, _session, socket) do
        {:ok,
         socket
         |> Mount.init_list_assigns(
           config_module: VendorListConfig,
           resource_name: :vendors
         )
         |> load_saved_views(), layout: false}
      end

  ## Options

  - `:config_module` - The ListViewConfig module (required)
  - `:resource_name` - Atom like `:vendors` used for current_page and empty list assign (required)
  - `:per_page` - Integer items per page (default 50)
  - `:selected_record_key` - Atom for the selected record assign (default: `selected_<singular>`)
  """

  import Phoenix.Component, only: [assign: 3]

  @default_per_page 50

  def init_list_assigns(socket, opts) do
    config_module = Keyword.fetch!(opts, :config_module)
    resource_name = Keyword.fetch!(opts, :resource_name)
    per_page = Keyword.get(opts, :per_page, @default_per_page)

    selected_record_key =
      Keyword.get_lazy(opts, :selected_record_key, fn ->
        resource_name
        |> Atom.to_string()
        |> String.trim_trailing("s")
        |> then(&String.to_existing_atom("selected_#{&1}"))
      end)

    {default_sort_field, default_sort_dir} = config_module.default_sort()

    page_title =
      resource_name
      |> Atom.to_string()
      |> Macro.camelize()
      |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")

    socket
    |> assign(:page_title, page_title)
    |> assign(:tenant, socket.assigns.selected_tenant)
    # Pagination
    |> assign(:page, 1)
    |> assign(:per_page, per_page)
    |> assign(:total_count, 0)
    |> assign(:total_pages, 1)
    # Sort and group
    |> assign(:sort_field, default_sort_field)
    |> assign(:sort_dir, default_sort_dir)
    |> assign(:group_by, nil)
    |> assign(:collapsed_groups, MapSet.new())
    # Columns
    |> assign(:all_columns, config_module.columns())
    |> assign(:visible_columns, config_module.default_visible_columns())
    # Selection
    |> assign(:selected_ids, MapSet.new())
    |> assign(:selected_id, nil)
    |> assign(selected_record_key, nil)
    # Filters
    |> assign(:filters, %{})
    # UI state
    |> assign(:show_shortcuts, false)
    |> assign(:show_group_sort_popover, false)
    |> assign(:show_column_picker, false)
    |> assign(:show_bulk_modal, false)
    |> assign(:pending_bulk_action, nil)
    |> assign(:selected_records_for_modal, [])
    |> assign(:active_tab, "overview")
    # Data
    |> assign(resource_name, [])
    |> assign(:versions, [])
    |> assign(:current_page, resource_name)
    # Detail pane state
    |> assign(:detail_expanded, false)
    # Form state
    |> assign(:form, nil)
    |> assign(:form_mode, nil)
    |> assign(:submitting, false)
    # Saved views
    |> assign(:saved_views, [])
    |> assign(:selected_view_id, nil)
    |> assign(:show_save_modal, false)
  end
end
