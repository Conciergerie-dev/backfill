# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AuditLogLive do
  @moduledoc """
  LiveView for the tenant-level Audit Log page.

  Provides a full list page with DataTable, filters, and detail pane
  for browsing audit logs. Admin-only access.
  """
  use BackfillWeb, :live_view

  alias Backfill.Accounts
  alias Backfill.Accounts.User
  alias Backfill.Audit.RecordLinks
  require Ash.Query

  alias BackfillWeb.Components.ListPage.ColumnPicker
  alias BackfillWeb.Components.ListPage.DataTable
  alias BackfillWeb.Components.ListPage.DetailPane
  alias BackfillWeb.Components.ListPage.GroupingSortPopover
  alias BackfillWeb.Components.ListPage.Layout, as: ListPageLayout
  alias BackfillWeb.Components.ListPage.SavedViews
  alias BackfillWeb.Components.ListPage.TableFilters
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Helpers.ListPage.Mount
  alias BackfillWeb.Helpers.ListPage.UrlState
  alias BackfillWeb.ListConfigs.AuditLogListConfig

  @filter_spec [action: "action", resource_type: "resource_type", user: "user"]

  use BackfillWeb.ListPage,
    config_module: AuditLogListConfig,
    resource_name: :audit_logs,
    load_fn: :load_audit_logs,
    push_url_fn: :push_url_params,
    select_fn: :select_log,
    clear_fn: :clear_selection,
    selected_record_key: :selected_log,
    push_url_replace: true,
    saved_views: %{
      scope: :audit_log,
      base_path: "/audit-log",
      filter_keys: %{"action" => :action, "resource_type" => :resource_type, "user" => :user}
    }

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]
    is_admin = tenant_user && tenant_user.role == :admin

    if is_admin do
      socket =
        socket
        |> Mount.init_list_assigns(
          config_module: AuditLogListConfig,
          resource_name: :audit_logs,
          selected_record_key: :selected_log
        )
        |> assign(:page_title, "Audit Log")
        |> assign(:current_page, :audit_log)
        |> assign(:actor_email, nil)
        |> assign(:filter_users, [])
        |> assign(:action_options, [%{id: "", name: "All Actions"}])
        |> assign(:resource_options, [%{id: "", name: "All Resources"}])

      socket =
        if connected?(socket) do
          socket
          |> load_filter_options()
          |> load_saved_views()
        else
          socket
        end

      {:ok, socket, layout: false}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = __lp_ensure_list_loaded__(socket, params, &parse_url_params/2)

    socket =
      case socket.assigns.live_action do
        :show ->
          maybe_select_log(socket, params["id"])

        _ ->
          socket
      end

    {:noreply, socket}
  end

  defp parse_url_params(socket, params) do
    UrlState.parse_list_params(socket, params, AuditLogListConfig, @filter_spec)
  end

  # ============================================================================
  # Data Loading
  # ============================================================================

  defp load_audit_logs(socket) do
    tenant_id = socket.assigns.tenant.id
    actor = socket.assigns[:actor]
    filters = socket.assigns[:filters] || %{}
    sort_field = socket.assigns[:sort_field] || "inserted_at"
    sort_dir = socket.assigns[:sort_dir] || :desc
    page = socket.assigns[:page] || 1
    per_page = socket.assigns[:per_page] || 50

    action_filter = filter_value(filters[:action])
    resource_type_filter = filter_value(filters[:resource_type])
    user_filter = filter_value(filters[:user])

    args = %{
      action_filter: action_filter,
      resource_type_filter: resource_type_filter,
      actor_id_filter: user_filter
    }

    sort_atom = String.to_existing_atom(sort_field)

    query =
      Backfill.Resources.AuditLog
      |> Ash.Query.for_read(:list_for_tenant, args, tenant: tenant_id, actor: actor)
      |> Ash.Query.sort([{sort_atom, sort_dir}])
      |> Ash.Query.limit(per_page)
      |> Ash.Query.offset((page - 1) * per_page)

    count = count_audit_logs(args, tenant_id, actor)
    total_pages = max(1, ceil(count / per_page))

    case Ash.read(query) do
      {:ok, events} ->
        socket
        |> assign(:audit_logs, events)
        |> assign(:total_count, count)
        |> assign(:total_pages, total_pages)

      {:error, _} ->
        socket
        |> assign(:audit_logs, [])
        |> assign(:total_count, 0)
        |> assign(:total_pages, 1)
    end
  end

  defp count_audit_logs(args, tenant_id, actor) do
    Backfill.Resources.AuditLog
    |> Ash.Query.for_read(:list_for_tenant, args, tenant: tenant_id, actor: actor)
    |> Ash.count!()
  end

  defp load_filter_options(socket) do
    tenant_id = socket.assigns.tenant.id
    actor = socket.assigns[:actor]

    all_events =
      Backfill.Resources.AuditLog
      |> Ash.Query.for_read(:list_for_tenant, %{}, tenant: tenant_id, actor: actor)
      |> Ash.read!()

    # Distinct actions → filter options
    action_options =
      all_events
      |> Enum.map(& &1.action)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(fn action -> %{id: action, name: action} end)

    # Distinct resource types → filter options
    resource_options =
      all_events
      |> Enum.map(& &1.resource_type)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(fn resource_type ->
        %{id: resource_type, name: humanize_resource_type(resource_type)}
      end)

    actor_labels_by_id =
      all_events
      |> Enum.reject(&is_nil(&1.actor_id))
      |> Enum.group_by(& &1.actor_id)
      |> Map.new(fn {id, events} ->
        label =
          Enum.find_value(events, fn
            %{actor_label: label} when is_binary(label) and label != "" -> label
            _ -> nil
          end)

        {id, label}
      end)

    # Distinct users → look up real names from DB
    user_ids =
      all_events
      |> Enum.map(& &1.actor_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    users_by_id =
      user_ids
      |> Accounts.get_users_by_ids()
      |> Map.new(&{&1.id, &1})

    filter_users =
      user_ids
      |> Enum.map(fn id ->
        case Map.get(users_by_id, id) do
          %{} = user ->
            %{id: id, name: user_option_label(user)}

          nil ->
            %{id: id, name: Map.get(actor_labels_by_id, id) || "Unknown user"}
        end
      end)
      |> Enum.sort_by(& &1.name)

    socket
    |> assign(:filter_users, [%{id: "", name: "All users"} | filter_users])
    |> assign(:action_options, [%{id: "", name: "All Actions"} | action_options])
    |> assign(:resource_options, [%{id: "", name: "All Resources"} | resource_options])
  end

  # ── Row Selection ─────────────────────────────────────────────────────

  @impl true
  def handle_event("filter_change", params, socket) do
    filters = %{
      action: params["action"] || socket.assigns.filters[:action] || "",
      resource_type: params["resource_type"] || socket.assigns.filters[:resource_type] || "",
      user: params["user"] || socket.assigns.filters[:user] || ""
    }

    socket =
      socket
      |> assign(:filters, filters)
      |> assign(:page, 1)

    {:noreply, push_url_params(socket)}
  end

  @impl true
  def handle_event("clear_filters", _params, socket) do
    socket =
      socket
      |> assign(:filters, %{action: "", resource_type: "", user: ""})
      |> assign(:page, 1)

    {:noreply, push_url_params(socket)}
  end

  @impl true
  def handle_event("select_record", %{"id" => id}, socket),
    do: {:noreply, select_log(socket, id)}

  @impl true
  def handle_event("close_detail", _params, socket),
    do: {:noreply, clear_selection(socket)}

  defp maybe_select_log(socket, nil), do: socket

  defp maybe_select_log(socket, id) do
    event = Enum.find(socket.assigns.audit_logs, &(&1.id == id))

    socket
    |> assign(:selected_log, event)
    |> assign(:selected_id, id)
    |> assign(:actor_email, resolve_actor_email(event))
  end

  defp select_log(socket, id) do
    event = Enum.find(socket.assigns.audit_logs, &(&1.id == id))

    socket
    |> assign(:selected_log, event)
    |> assign(:selected_id, id)
    |> assign(:actor_email, resolve_actor_email(event))
    |> push_url_params()
  end

  defp resolve_actor_email(%{actor_type: "user", actor_id: id}) when is_binary(id) do
    case Accounts.get_user(id) do
      %{email: email} -> email
      _ -> nil
    end
  end

  defp resolve_actor_email(_), do: nil

  defp clear_selection(socket) do
    socket
    |> assign(:selected_log, nil)
    |> assign(:selected_id, nil)
    |> assign(:actor_email, nil)
    |> push_url_params()
  end

  @impl true
  def handle_info({"filter_action_selected", %{id: id}}, socket) do
    {:noreply, select_filter(socket, :action, id)}
  end

  @impl true
  def handle_info({"filter_resource_selected", %{id: id}}, socket) do
    {:noreply, select_filter(socket, :resource_type, id)}
  end

  @impl true
  def handle_info({"filter_user_selected", %{id: id}}, socket) do
    {:noreply, select_filter(socket, :user, id)}
  end

  defp push_url_params(socket) do
    params = UrlState.build_list_params(socket, AuditLogListConfig, @filter_spec)
    selected_id = socket.assigns.selected_id

    base = if selected_id, do: "/audit-log/#{selected_id}", else: "/audit-log"

    path =
      if params == %{},
        do: base,
        else: base <> "?" <> Plug.Conn.Query.encode(params)

    push_patch(socket, to: path, replace: true)
  end

  # ============================================================================
  # Render
  # ============================================================================

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <ListPageLayout.list_page_layout
        title="Audit Log"
        total_count={@total_count}
        selected_count={MapSet.size(@selected_ids)}
        show_detail={@selected_log != nil}
        show_pagination={@total_count > 0}
      >
        <:header_actions>
          <SavedViews.saved_view_selector
            scope={:audit_log}
            saved_views={@saved_views}
            selected_view_id={@selected_view_id}
            show_save_modal={@show_save_modal}
          />
        </:header_actions>

        <:toolbar>
          <GroupingSortPopover.grouping_sort_buttons
            group_by={@group_by}
            group_options={AuditLogListConfig.group_options()}
            sort_field={@sort_field}
            sort_dir={@sort_dir}
            sort_options={AuditLogListConfig.sort_options()}
          />
          <ColumnPicker.column_picker
            columns={AuditLogListConfig.columns()}
            visible_columns={@visible_columns}
          />
        </:toolbar>

        <:filters>
          <TableFilters.table_filters
            filters={@filters}
            filter_config={[]}
            extra_filter_count={active_filter_count(@filters)}
          >
            <:extra_filters>
              <div class="min-w-[220px]">
                <label class="block text-xs font-medium text-base-content/60 mb-1">Action</label>
                <.live_component
                  module={SearchableSelect}
                  id="filter-action-select"
                  name="action"
                  value={@filters[:action] || ""}
                  options={@action_options}
                  placeholder="All actions"
                  on_select="filter_action_selected"
                  allow_clear={true}
                  input_class="h-10 text-sm"
                />
              </div>

              <div class="min-w-[220px]">
                <label class="block text-xs font-medium text-base-content/60 mb-1">Resource</label>
                <.live_component
                  module={SearchableSelect}
                  id="filter-resource-select"
                  name="resource_type"
                  value={@filters[:resource_type] || ""}
                  options={@resource_options}
                  placeholder="All resources"
                  on_select="filter_resource_selected"
                  allow_clear={true}
                  input_class="h-10 text-sm"
                />
              </div>

              <div class="min-w-[220px]">
                <label class="block text-xs font-medium text-base-content/60 mb-1">User</label>
                <.live_component
                  module={SearchableSelect}
                  id="filter-user-select"
                  name="user"
                  value={@filters[:user] || ""}
                  options={@filter_users}
                  placeholder="All users"
                  on_select="filter_user_selected"
                  allow_clear={true}
                  input_class="h-10 text-sm"
                />
              </div>
            </:extra_filters>
          </TableFilters.table_filters>
        </:filters>

        <:table>
          <div class="flex-1 flex flex-col min-h-0">
            <DataTable.data_table
              id="audit-log-table"
              records={if @group_by, do: group_audit_logs(@audit_logs, @group_by), else: @audit_logs}
              columns={AuditLogListConfig.columns()}
              sort_field={@sort_field}
              sort_dir={@sort_dir}
              group_by={@group_by}
              selected_ids={@selected_ids}
              selected_id={@selected_id}
              show_checkbox={false}
              table_min_width="min-w-[980px]"
              empty_title="No audit log entries yet."
            >
              <:row :let={event}>
                <td class="px-4 py-3 text-xs text-base-content/60 whitespace-nowrap">
                  {format_timestamp(event.inserted_at)}
                </td>
                <td class="px-4 py-3 text-sm">
                  <div class="flex items-center gap-2">
                    <span class={[
                      "size-6 rounded-full flex items-center justify-center text-xs font-medium shrink-0",
                      actor_badge_class(event.actor_type)
                    ]}>
                      {actor_initials(event.actor_label)}
                    </span>
                    <span class="truncate">{event.actor_label || event.actor_type}</span>
                  </div>
                </td>
                <td class="px-4 py-3">
                  <span class="font-mono text-xs bg-base-200 px-1.5 py-0.5 rounded">
                    {event.action}
                  </span>
                </td>
                <td class="px-4 py-3 text-sm">
                  {humanize_resource_type(event.resource_type)}
                </td>
                <td class="px-4 py-3 text-sm text-base-content/70 truncate max-w-xs">
                  {event.summary}
                </td>
                <td class="px-4 py-3 text-xs font-mono text-base-content/50">
                  {event.ip_address || "—"}
                </td>
              </:row>
              <:group_header :let={%{group_key: group_key}}>
                <span>{group_key || "Ungrouped"}</span>
              </:group_header>
            </DataTable.data_table>
          </div>
        </:table>

        <:detail>
          <%= if @selected_log do %>
            <DetailPane.detail_pane
              id="audit-log-detail-pane"
              title={@selected_log.action}
              breadcrumbs={[{"Audit Log", ~p"/audit-log"}]}
              expanded={@detail_expanded}
              on_toggle_expand="toggle_detail_expand"
            >
              <.event_detail event={@selected_log} actor_email={@actor_email} />
            </DetailPane.detail_pane>
          <% end %>
        </:detail>
      </ListPageLayout.list_page_layout>
    </Layouts.app>
    """
  end

  # ============================================================================
  # Detail View Component
  # ============================================================================

  attr(:event, :map, required: true)
  attr(:actor_email, :string, default: nil)

  defp event_detail(assigns) do
    assigns =
      assigns
      |> assign(:metadata_display_data, RecordLinks.metadata_display_data(assigns.event.metadata))
      |> assign(:related_record_links, RecordLinks.related_record_links(assigns.event))

    ~H"""
    <div class="p-6 space-y-6">
      <%!-- Header --%>
      <div class="space-y-2">
        <h2 class="text-lg font-semibold text-base-content">{@event.summary}</h2>
        <p class="text-sm text-base-content/60">
          {format_timestamp(@event.inserted_at)}
        </p>
      </div>

      <%!-- Actor Info --%>
      <div class="bg-base-200/50 rounded-lg p-4">
        <div class="grid grid-cols-2 gap-3 text-sm">
          <div>
            <span class="text-base-content/50">Name</span>
            <p class="font-medium">{@event.actor_label || "—"}</p>
            <%= if @actor_email do %>
              <p class="text-xs text-base-content/50">{@actor_email}</p>
            <% end %>
          </div>
          <div>
            <span class="text-base-content/50">IP Address</span>
            <p class="font-mono text-xs">{@event.ip_address || "—"}</p>
          </div>
        </div>
      </div>

      <%!-- Action Details --%>
      <div class="bg-base-200/50 rounded-lg p-4 space-y-3">
        <h3 class="text-sm font-medium text-base-content">Action</h3>
        <div class="grid grid-cols-2 gap-3 text-sm">
          <div>
            <span class="block text-base-content/50">Action</span>
            <span class="font-mono text-xs bg-base-300 px-2 py-1 rounded inline-block mt-1">{@event.action}</span>
          </div>
          <div>
            <span class="text-base-content/50">Resource Type</span>
            <p class="font-medium">{humanize_resource_type(@event.resource_type)}</p>
          </div>
          <%= if @event.resource_id do %>
            <div class="col-span-2">
              <% resource_path = RecordLinks.record_path(@event.resource_type, @event.resource_id, @event.metadata) %>
              <span class="block text-base-content/50">Resource</span>
              <%= if !destroy_event?(@event) && resource_path do %>
                <.link
                  navigate={resource_path}
                  class="font-mono text-xs text-primary hover:underline mt-1 inline-block"
                >
                  {humanize_resource_type(@event.resource_type)} {String.slice(@event.resource_id, 0..7) <> ".."}
                </.link>
              <% else %>
                <p class="font-mono text-xs mt-1">{@event.resource_id}</p>
              <% end %>
            </div>
          <% end %>
        </div>
      </div>

      <%!-- Related Records --%>
      <%= if @related_record_links != [] do %>
        <div id="audit-log-related-records" class="bg-base-200/50 rounded-lg p-4 space-y-3">
          <h3 class="text-sm font-medium text-base-content">Records</h3>
          <div class="flex flex-wrap gap-2">
            <%= for link <- @related_record_links do %>
              <.record_link_pill link={link} compact={false} />
            <% end %>
          </div>
        </div>
      <% end %>

      <%!-- Metadata --%>
      <%= if @metadata_display_data != %{} do %>
        <div class="bg-base-200/50 rounded-lg p-4 space-y-3">
          <h3 class="text-sm font-medium text-base-content">Changes</h3>
          <.metadata_table display_data={@metadata_display_data} event={@event} />
        </div>
      <% end %>
    </div>
    """
  end

  attr(:display_data, :map, required: true)
  attr(:event, :map, required: true)

  defp metadata_table(assigns) do
    ~H"""
    <div class="divide-y divide-base-300 rounded bg-base-300/50">
      <%= for {key, value} <- Enum.sort(@display_data) do %>
        <div class="flex justify-between gap-4 px-3 py-2 text-sm">
          <span class="text-base-content/60 font-medium shrink-0">{humanize_key(key)}</span>
          <div class="min-w-0 flex-1 flex justify-end">
            <.metadata_value meta_key={key} value={value} event={@event} />
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  attr(:meta_key, :any, required: true)
  attr(:value, :any, required: true)
  attr(:event, :map, required: true)

  defp metadata_value(assigns) do
    assigns =
      assign(
        assigns,
        :record_link,
        RecordLinks.metadata_record_link(assigns.meta_key, assigns.value, assigns.event)
      )

    ~H"""
    <%= cond do %>
      <% diff_value?(@value) -> %>
        <span class="text-right font-mono text-xs flex items-center gap-1.5">
          <span class="text-base-content/40 line-through">{format_meta_value(@value["from"])}</span>
          <span class="text-base-content/30">&rarr;</span>
          <span class="text-base-content">{format_meta_value(@value["to"])}</span>
        </span>
      <% @record_link -> %>
        <.record_link_pill link={@record_link} compact={true} />
      <% is_map(@value) -> %>
        <div class="w-full max-w-2xl divide-y divide-base-300/80 rounded bg-base-100/50 text-xs">
          <%= for {key, value} <- Enum.sort(@value) do %>
            <div class="flex justify-between gap-3 px-2 py-1.5">
              <span class="text-base-content/50 shrink-0">{humanize_key(key)}</span>
              <div class="min-w-0 flex-1 flex justify-end">
                <.metadata_value meta_key={key} value={value} event={@event} />
              </div>
            </div>
          <% end %>
        </div>
      <% true -> %>
        <span class="text-base-content text-right truncate font-mono text-xs">
          {format_meta_value(@value)}
        </span>
    <% end %>
    """
  end

  attr(:link, :map, required: true)
  attr(:compact, :boolean, default: false)

  defp record_link_pill(assigns) do
    ~H"""
    <.link
      navigate={@link["path"]}
      class={[
        "inline-flex items-center gap-1.5 rounded border border-primary/20 bg-primary/10 text-primary hover:bg-primary/15 hover:border-primary/40",
        @compact && "px-2 py-0.5 text-xs font-mono",
        !@compact && "px-2.5 py-1 text-sm font-medium"
      ]}
    >
      <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
      <span>{RecordLinks.record_link_label(@link)}</span>
    </.link>
    """
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp select_filter(socket, key, id) do
    value = if id in [nil, ""], do: "", else: id
    filters = Map.put(socket.assigns.filters || %{}, key, value)

    socket
    |> assign(:filters, filters)
    |> assign(:page, 1)
    |> push_url_params()
  end

  defp filter_value(value) when value in [nil, ""], do: nil
  defp filter_value(value), do: value

  defp user_option_label(user) do
    name = User.full_name(user) || user.email || "Unknown user"

    case user.email do
      email when is_binary(email) and email != "" -> "#{name} <#{email}>"
      _ -> name
    end
  end

  defp active_filter_count(filters) do
    [:action, :resource_type, :user]
    |> Enum.count(&(Map.get(filters, &1) not in [nil, ""]))
  end

  defp group_audit_logs(records, "action") do
    Enum.group_by(records, fn event -> event.action || "Unknown action" end)
  end

  defp group_audit_logs(records, "resource_type") do
    Enum.group_by(records, fn event -> humanize_resource_type(event.resource_type) end)
  end

  defp group_audit_logs(records, "actor_label") do
    Enum.group_by(records, &actor_group_label/1)
  end

  defp group_audit_logs(records, _), do: %{"All" => records}

  defp actor_group_label(%{actor_label: label}) when is_binary(label) and label != "",
    do: label

  defp actor_group_label(%{actor_type: type}) when is_binary(type), do: humanize_key(type)
  defp actor_group_label(_), do: "Unknown user"

  defp destroy_event?(%{action: action}) when is_binary(action),
    do: String.contains?(action, "destroy")

  defp destroy_event?(_), do: false

  defp diff_value?(%{"from" => _, "to" => _}), do: true
  defp diff_value?(_), do: false

  defp format_meta_value(nil), do: "—"
  defp format_meta_value(v) when is_binary(v), do: v
  defp format_meta_value(v) when is_number(v), do: to_string(v)
  defp format_meta_value(v) when is_boolean(v), do: to_string(v)
  defp format_meta_value(v) when is_map(v) or is_list(v), do: Jason.encode!(v)

  defp humanize_key(key) when is_binary(key) do
    key |> String.replace("_", " ") |> String.capitalize()
  end

  defp humanize_key(key), do: to_string(key)

  defp format_timestamp(nil), do: "—"
  defp format_timestamp(%DateTime{} = dt), do: Calendar.strftime(dt, "%b %d, %Y %H:%M:%S")
  defp format_timestamp(%NaiveDateTime{} = dt), do: Calendar.strftime(dt, "%b %d, %Y %H:%M:%S")
  defp format_timestamp(_), do: "—"

  defp actor_badge_class("user"), do: "bg-primary/20 text-primary"
  defp actor_badge_class("api"), do: "bg-info/20 text-info"
  defp actor_badge_class(_), do: "bg-base-300 text-base-content/60"

  defp actor_initials(nil), do: "S"

  defp actor_initials(label) when is_binary(label) do
    label
    |> String.split(~r/[\s@.]/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
    |> String.slice(0..1)
  end

  defp humanize_resource_type(nil), do: "—"

  defp humanize_resource_type(type) when is_binary(type) do
    type
    |> String.replace("_", " ")
    |> String.split(" ")
    |> Enum.map_join(" ", &String.capitalize/1)
  end
end
