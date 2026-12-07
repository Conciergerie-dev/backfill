# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.FilesLive do
  @moduledoc """
  LiveView for the File Cabinet page.

  Shows all uploaded files in a flat list with detail pane,
  download/delete actions, and linked record navigation.
  """
  use BackfillWeb, :live_view

  require Ash.Query

  alias Ash.Query
  alias Backfill.Domains.Import
  alias Backfill.Resources.Upload
  alias Backfill.Uploads.LinkResolver
  alias BackfillWeb.Components.ListPage.BulkActionBar
  alias BackfillWeb.Components.ListPage.BulkActionModal
  alias BackfillWeb.Components.ListPage.ColumnPicker
  alias BackfillWeb.Components.ListPage.DataTable
  alias BackfillWeb.Components.ListPage.DetailPane
  alias BackfillWeb.Components.ListPage.GroupingSortPopover
  alias BackfillWeb.Components.ListPage.Layout, as: ListPageLayout
  alias BackfillWeb.Components.ListPage.SavedViews
  alias BackfillWeb.Components.ListPage.TableFilters
  alias BackfillWeb.Components.StatusBadge
  alias BackfillWeb.Helpers.ListPage.Events
  alias BackfillWeb.Helpers.ListPage.Mount
  alias BackfillWeb.Helpers.ListPage.UrlState
  alias BackfillWeb.ListConfigs.FileListConfig
  alias BackfillWeb.StorageDownloadController

  import BackfillWeb.CoreComponents, only: [icon: 1]
  import BackfillWeb.Helpers.Formatting, only: [format_date: 1]

  @filter_spec [search: "search", upload_type: "type", status: "status"]

  use BackfillWeb.ListPage,
    config_module: FileListConfig,
    resource_name: :files,
    load_fn: :load_files,
    push_url_fn: :push_url_params,
    select_fn: :select_file,
    clear_fn: :clear_selection,
    load_detail_fn: :load_file_detail,
    push_url_replace: true,
    saved_views: %{
      scope: :files,
      base_path: "/files",
      filter_keys: %{"type" => :upload_type, "status" => :status, "search" => :search}
    }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> Mount.init_list_assigns(config_module: FileListConfig, resource_name: :files)
     |> assign(:link_map, %{})
     |> load_saved_views(), layout: false}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = __lp_ensure_list_loaded__(socket, params, &parse_url_params/2)

    socket =
      case socket.assigns.live_action do
        :show ->
          file_id = params["id"]

          socket
          |> assign(:selected_id, file_id)
          |> load_file_detail(file_id)

        :index ->
          socket
          |> assign(:selected_id, nil)
          |> assign(:selected_file, nil)
      end

    {:noreply, socket}
  end

  defp parse_url_params(socket, params) do
    UrlState.parse_list_params(socket, params, FileListConfig, @filter_spec)
  end

  defp push_url_params(socket) do
    params = UrlState.build_list_params(socket, FileListConfig, @filter_spec)

    selected_id = socket.assigns.selected_id
    base = if selected_id, do: "/files/#{selected_id}", else: "/files"
    path = if params == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(params)
    push_patch(socket, to: path, replace: true)
  end

  @impl true
  def render(assigns) do
    visible_cols =
      Enum.filter(assigns.all_columns, fn col ->
        col.id in assigns.visible_columns
      end)

    assigns = assign(assigns, :visible_cols, visible_cols)

    ~H"""
    <Layouts.app {assigns}>
      <ListPageLayout.list_page_layout
        title="File Cabinet"
        total_count={@total_count}
        selected_count={MapSet.size(@selected_ids)}
        show_detail={@selected_file != nil}
        page={@page}
        total_pages={@total_pages}
        per_page={@per_page}
        record_name="files"
      >
        <:header_actions>
          <SavedViews.saved_view_selector
            scope={:files}
            saved_views={@saved_views}
            selected_view_id={@selected_view_id}
            show_save_modal={@show_save_modal}
          />
        </:header_actions>

        <:toolbar>
          <GroupingSortPopover.grouping_sort_buttons
            group_by={@group_by}
            group_options={FileListConfig.group_options()}
            sort_field={@sort_field}
            sort_dir={@sort_dir}
            sort_options={FileListConfig.sort_options()}
            group_event="change_group"
            sort_event="change_sort"
          />
          <ColumnPicker.column_picker
            columns={@all_columns}
            visible_columns={@visible_columns}
          />
        </:toolbar>

        <:filters>
          <TableFilters.table_filters
            filters={@filters}
            filter_config={FileListConfig.filter_config()}
          />
        </:filters>

        <:table>
          <div class="flex-1 flex flex-col min-h-0">
            <div
              id="files-table-container"
              class="flex flex-1 min-h-0"
              phx-window-keydown="inbox_keydown"
            >
              <DataTable.data_table
                id="files-table"
                records={group_records(@files, @group_by)}
                columns={@visible_cols}
                selected_ids={@selected_ids}
                selected_id={@selected_id}
                sort_field={@sort_field}
                sort_dir={@sort_dir}
                group_by={@group_by}
                collapsed_groups={@collapsed_groups}
                show_detail={@selected_file != nil}
                row_click_event="select_record"
                empty_icon="hero-folder-open"
                empty_title="No files found"
                empty_subtitle="Files will appear here when you upload documents, attachments, or spreadsheets"
              >
                <:row :let={file}>
                  <td class="px-4 py-3 text-sm">
                    <div class="flex items-center gap-2">
                      <.icon name={file_type_icon(file.content_type)} class="size-4 text-base-content/50 shrink-0" />
                      <span class="truncate"><%= file.filename %></span>
                    </div>
                  </td>
                  <td class="px-4 py-3 text-sm w-36"><.upload_type_badge type={get_in(file.meta, ["upload_type"])} /></td>
                  <td class="px-4 py-3 text-sm w-28"><StatusBadge.status_badge status={file.status} /></td>
                  <td class="px-4 py-3 text-sm w-24 text-right"><%= format_byte_size(file.byte_size) %></td>
                  <td class="px-4 py-3 text-sm w-48">
                    <%= if link_info = @link_map[file.id] do %>
                      <.link navigate={link_info.path} class="text-primary hover:underline truncate block">
                        <%= link_info.label %>
                      </.link>
                    <% else %>
                      <span class="text-base-content/40">-</span>
                    <% end %>
                  </td>
                  <td class="px-4 py-3 text-sm w-36 text-base-content/70"><%= format_date(file.inserted_at) %></td>
                </:row>
                <:group_header :let={%{group_key: group_key}}>
                  <span><%= format_group_key(group_key) %></span>
                </:group_header>
              </DataTable.data_table>

              <%= if @selected_file do %>
                <DetailPane.detail_pane
                  title={@selected_file.filename}
                  breadcrumbs={[{"File Cabinet", ~p"/files"}]}
                  expanded={@detail_expanded}
                  on_toggle_expand="toggle_detail_expand"
                >
                  <:actions>
                    <button
                      type="button"
                      phx-click="download_file"
                      phx-value-id={@selected_file.id}
                      class="btn btn-ghost btn-sm gap-1"
                    >
                      <.icon name="hero-arrow-down-tray" class="size-4" />
                      Download
                    </button>
                    <button
                      type="button"
                      phx-click="delete_file"
                      phx-value-id={@selected_file.id}
                      class="btn btn-ghost btn-sm gap-1 text-error"
                      data-confirm="Delete this file? It will be removed from the File Cabinet but linked records won't be affected."
                    >
                      <.icon name="hero-trash" class="size-4" />
                      Delete
                    </button>
                  </:actions>

                  <.file_detail
                    file={@selected_file}
                    link_info={@link_map[@selected_file.id]}
                    actor={@actor}
                  />
                </DetailPane.detail_pane>
              <% end %>
            </div>
          </div>
        </:table>

        <:bulk_actions>
          <BulkActionBar.bulk_action_bar
            selected_count={MapSet.size(@selected_ids)}
            actions={FileListConfig.bulk_actions()}
          />
        </:bulk_actions>
      </ListPageLayout.list_page_layout>

      <%= if @show_bulk_modal && @pending_bulk_action do %>
        <BulkActionModal.bulk_action_modal
          action={@pending_bulk_action}
          selected_records={@selected_records_for_modal}
          on_confirm="confirm_bulk_action"
          on_cancel="cancel_bulk_action"
          record_display_fn={&file_display/1}
        />
      <% end %>
    </Layouts.app>
    """
  end

  # ============================================================================
  # Detail Pane Component
  # ============================================================================

  attr(:file, :map, required: true)
  attr(:link_info, :map, default: nil)
  attr(:actor, :map, required: true)

  defp file_detail(assigns) do
    preview_url =
      if image_file?(assigns.file.content_type) && assigns.file.storage_path do
        StorageDownloadController.upload_preview_url(
          assigns.file.id,
          assigns.actor
        )
      end

    assigns = assign(assigns, :preview_url, preview_url)

    ~H"""
    <div class="p-4 space-y-6">
      <%= if @preview_url do %>
        <div class="rounded-lg overflow-hidden border border-neutral bg-base-200/30">
          <img src={@preview_url} alt={@file.filename} class="w-full max-h-48 object-contain" />
        </div>
      <% end %>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <dl class="space-y-3 text-sm">
          <div class="flex justify-between">
            <dt class="text-base-content/60">Type</dt>
            <dd><.upload_type_badge type={get_in(@file.meta, ["upload_type"])} /></dd>
          </div>
          <div class="flex justify-between">
            <dt class="text-base-content/60">Status</dt>
            <dd><StatusBadge.status_badge status={@file.status} /></dd>
          </div>
          <div class="flex justify-between">
            <dt class="text-base-content/60">Size</dt>
            <dd><%= format_byte_size(@file.byte_size) %></dd>
          </div>
          <div class="flex justify-between">
            <dt class="text-base-content/60">Format</dt>
            <dd class="text-base-content/80"><%= @file.content_type || "unknown" %></dd>
          </div>
          <div class="flex justify-between">
            <dt class="text-base-content/60">Uploaded</dt>
            <dd class="text-base-content/80"><%= format_date(@file.inserted_at) %></dd>
          </div>
        </dl>
      </div>

      <%= if @link_info do %>
        <div class="bg-base-200/30 rounded-lg border border-neutral overflow-hidden">
          <div class="px-4 py-2.5 border-b border-neutral bg-base-200/50">
            <h3 class="text-xs font-medium text-base-content/60 uppercase tracking-wider">Linked To</h3>
          </div>
          <div class="p-4">
            <.link navigate={@link_info.path} class="flex items-center gap-2 text-sm text-primary hover:underline">
              <.icon name={link_type_icon(@link_info.type)} class="size-4" />
              <span><%= @link_info.label %></span>
            </.link>
            <%= if @link_info.status do %>
              <div class="mt-1 text-xs text-base-content/50 ml-6">
                Status: <%= @link_info.status %>
              </div>
            <% end %>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # ============================================================================
  # Event Handlers
  # ============================================================================

  @impl true
  def handle_event("filter_change", params, socket) do
    filters = %{
      search: params["search"] || "",
      upload_type: params["upload_type"] || params["type"] || "",
      status: params["status"] || ""
    }

    Events.filter_change(socket, filters, &push_url_params/1)
  end

  @impl true
  def handle_event("clear_filters", _params, socket),
    do: Events.clear_filters(socket, &push_url_params/1)

  @impl true
  def handle_event("select_record", %{"id" => id}, socket),
    do: {:noreply, select_file(socket, id)}

  @impl true
  def handle_event("close_detail", _params, socket),
    do: {:noreply, clear_selection(socket)}

  @impl true
  def handle_event("download_file", %{"id" => id}, socket) do
    case find_file(socket, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "File not found")}

      file ->
        case download_url(file, socket.assigns.actor) do
          nil -> {:noreply, put_flash(socket, :error, "File not found")}
          url -> {:noreply, redirect(socket, external: url)}
        end
    end
  end

  @impl true
  def handle_event("delete_file", %{"id" => id}, socket) do
    case find_file(socket, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "File not found")}

      file ->
        case Import.soft_delete_upload(file,
               tenant: socket.assigns.tenant.id,
               actor: socket.assigns[:actor]
             ) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(:selected_file, nil)
             |> assign(:selected_id, nil)
             |> load_files()
             |> push_url_params()
             |> put_flash(:success, "File deleted")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Failed to delete file")}
        end
    end
  end

  # Bulk action handler for download
  @impl true
  def handle_event("confirm_bulk_action", %{"action" => "download"}, socket) do
    selected = get_selected_files(socket)

    urls =
      selected
      |> Enum.map(&download_url(&1, socket.assigns.actor))
      |> Enum.reject(&is_nil/1)

    case urls do
      [url] ->
        {:noreply,
         socket
         |> assign(:show_bulk_modal, false)
         |> assign(:pending_bulk_action, nil)
         |> redirect(external: url)}

      urls when urls != [] ->
        {:noreply,
         socket
         |> assign(:show_bulk_modal, false)
         |> assign(:pending_bulk_action, nil)
         |> push_event("multi_download", %{urls: urls})}

      [] ->
        {:noreply,
         socket
         |> assign(:show_bulk_modal, false)
         |> assign(:pending_bulk_action, nil)
         |> put_flash(:error, "No files selected")}
    end
  end

  # Bulk action handler for delete
  @impl true
  def handle_event("confirm_bulk_action", %{"action" => "delete"}, socket) do
    selected = get_selected_files(socket)

    Enum.each(selected, fn file ->
      Import.soft_delete_upload(file,
        tenant: socket.assigns.tenant.id,
        actor: socket.assigns[:actor]
      )
    end)

    {:noreply,
     socket
     |> assign(:show_bulk_modal, false)
     |> assign(:pending_bulk_action, nil)
     |> assign(:selected_ids, MapSet.new())
     |> assign(:selected_file, nil)
     |> assign(:selected_id, nil)
     |> load_files()
     |> put_flash(:success, "#{length(selected)} file(s) deleted")}
  end

  # ============================================================================
  # Data Loading
  # ============================================================================

  defp load_files(socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]
    offset = (socket.assigns.page - 1) * socket.assigns.per_page
    filters = socket.assigns.filters

    query =
      Upload
      |> Query.for_read(
        :list_for_tenant,
        %{
          upload_type: presence(Map.get(filters, :upload_type, "")),
          status: parse_status_filter(Map.get(filters, :status, ""))
        },
        actor: actor,
        tenant: tenant.id
      )
      |> maybe_filter_search(Map.get(filters, :search, ""))
      |> apply_sort(socket.assigns.sort_field, socket.assigns.sort_dir)
      |> Query.offset(offset)
      |> Query.limit(socket.assigns.per_page)

    case Ash.read(query) do
      {:ok, files} ->
        count = count_files(filters, tenant.id, actor)
        total_pages = max(1, ceil(count / socket.assigns.per_page))

        link_map = LinkResolver.resolve_batch(files, tenant: tenant.id)

        socket
        |> assign(:total_count, count)
        |> assign(:total_pages, total_pages)
        |> assign(:files, files)
        |> assign(:link_map, link_map)

      {:error, _} ->
        socket
        |> assign(:total_count, 0)
        |> assign(:total_pages, 1)
        |> assign(:files, [])
        |> assign(:link_map, %{})
    end
  end

  defp load_file_detail(socket, file_id) do
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]

    case Ash.get(Upload, file_id, tenant: tenant.id, actor: actor) do
      {:ok, file} ->
        link_map = LinkResolver.resolve_batch([file], tenant: tenant.id)

        socket
        |> assign(:selected_file, file)
        |> update(:link_map, &Map.merge(&1, link_map))

      {:error, _} ->
        assign(socket, :selected_file, nil)
    end
  end

  defp count_files(filters, tenant_id, actor) do
    Upload
    |> Query.for_read(
      :list_for_tenant,
      %{
        upload_type: presence(Map.get(filters, :upload_type, "")),
        status: parse_status_filter(Map.get(filters, :status, ""))
      },
      actor: actor,
      tenant: tenant_id
    )
    |> maybe_filter_search(Map.get(filters, :search, ""))
    |> Ash.count!()
  end

  defp maybe_filter_search(query, ""), do: query
  defp maybe_filter_search(query, nil), do: query

  defp maybe_filter_search(query, search) do
    like = "%#{search}%"
    Query.filter(query, ilike(filename, ^like))
  end

  defp apply_sort(query, field, dir) do
    sort_field =
      case field do
        "filename" -> :filename
        "byte_size" -> :byte_size
        "status" -> :status
        "inserted_at" -> :inserted_at
        _ -> :inserted_at
      end

    Query.sort(query, [{sort_field, dir}])
  end

  defp group_records(records, nil), do: records

  defp group_records(records, "upload_type") do
    Enum.group_by(records, fn r -> get_in(r.meta, ["upload_type"]) || "unknown" end)
  end

  defp group_records(records, "status") do
    Enum.group_by(records, fn r -> to_string(r.status) end)
  end

  defp group_records(records, _), do: records

  # ============================================================================
  # Helpers
  # ============================================================================

  defp find_file(socket, id) do
    Enum.find(socket.assigns.files, fn f -> f.id == id end) ||
      case Ash.get(Upload, id,
             tenant: socket.assigns.tenant.id,
             actor: socket.assigns[:actor]
           ) do
        {:ok, file} -> file
        _ -> nil
      end
  end

  defp get_selected_files(socket) do
    ids = MapSet.to_list(socket.assigns.selected_ids)
    Enum.filter(socket.assigns.files, fn f -> f.id in ids end)
  end

  defp download_url(file, actor) do
    StorageDownloadController.upload_preview_url(
      file.id,
      actor
    )
  end

  defp parse_status_filter(""), do: nil
  defp parse_status_filter(nil), do: nil
  defp parse_status_filter(s) when is_binary(s), do: String.to_existing_atom(s)
  defp parse_status_filter(s), do: s

  defp presence(""), do: nil
  defp presence(nil), do: nil
  defp presence(value), do: value

  defp format_byte_size(nil), do: "-"
  defp format_byte_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_byte_size(bytes) when bytes < 1_048_576, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_byte_size(bytes), do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  defp file_type_icon(nil), do: "hero-document"

  defp file_type_icon(ct) when is_binary(ct) do
    cond do
      String.starts_with?(ct, "image/") ->
        "hero-photo"

      ct == "application/pdf" ->
        "hero-document"

      String.contains?(ct, "spreadsheet") or String.contains?(ct, "csv") or
          String.contains?(ct, "excel") ->
        "hero-table-cells"

      true ->
        "hero-document"
    end
  end

  defp image_file?(nil), do: false
  defp image_file?(ct), do: String.starts_with?(ct, "image/")

  defp link_type_icon(:import_job), do: "hero-arrow-down-on-square"
  defp link_type_icon(:inbox_task), do: "hero-inbox"
  defp link_type_icon(:invoice), do: "hero-document-currency-dollar"
  defp link_type_icon(:expense), do: "hero-receipt-percent"
  defp link_type_icon(_), do: "hero-link"

  attr(:type, :string, default: nil)

  defp upload_type_badge(%{type: nil} = assigns) do
    ~H"""
    <span class="text-xs px-2 py-0.5 rounded-full bg-base-200 text-base-content/50">Unknown</span>
    """
  end

  defp upload_type_badge(assigns) do
    {label, color} = upload_type_display(assigns.type)
    assigns = assign(assigns, label: label, color: color)

    ~H"""
    <span class={"text-xs px-2 py-0.5 rounded-full #{@color}"}>
      <%= @label %>
    </span>
    """
  end

  defp upload_type_display("csv_import"), do: {"CSV Import", "bg-info/20 text-info"}
  defp upload_type_display("document_extraction"), do: {"Document", "bg-warning/20 text-warning"}

  defp upload_type_display("invoice_attachment"),
    do: {"Invoice Attachment", "bg-primary/20 text-primary"}

  defp upload_type_display("expense_receipt"),
    do: {"Expense Receipt", "bg-success/20 text-success"}

  defp upload_type_display(_), do: {"Other", "bg-base-200 text-base-content/50"}

  defp format_group_key("csv_import"), do: "CSV Imports"
  defp format_group_key("document_extraction"), do: "Documents"
  defp format_group_key("invoice_attachment"), do: "Invoice Attachments"
  defp format_group_key("expense_receipt"), do: "Expense Receipts"
  defp format_group_key("pending"), do: "Pending"
  defp format_group_key("uploaded"), do: "Uploaded"
  defp format_group_key("committed"), do: "Committed"
  defp format_group_key("failed"), do: "Failed"
  defp format_group_key(key), do: key || "Unknown"

  defp file_display(file), do: file.filename
end
