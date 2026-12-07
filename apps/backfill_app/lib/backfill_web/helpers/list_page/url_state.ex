# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.UrlState do
  @moduledoc """
  URL-based state management for list views with detail panes.

  Provides reusable functions for managing record selection via URLs
  and filter persistence in query parameters.

  ## Usage

  In your LiveView:

      import BackfillWeb.Helpers.ListPage.UrlState

      def handle_event("select_record", %{"id" => id}, socket) do
        {:noreply, push_record_url(socket, id)}
      end

      def handle_event("close_detail", _params, socket) do
        {:noreply, push_record_url(socket, nil)}
      end
  """

  import Phoenix.LiveView, only: [push_patch: 2]

  @doc """
  Push a URL with optional record selection and preserved filters.

  ## Options

  - `:base_path` - Base path for the route (required)
  - `:record_path_fn` - Function to generate path with record ID (optional)
  - `:filters` - Map of filter key/values to persist in query string (optional)

  ## Examples

      # Simple usage with static base path
      push_record_url(socket, "txn-123",
        base_path: "/banking/acct-456",
        filters: %{status: "pending"}
      )
      # => push_patch to "/banking/acct-456/transactions/txn-123?status=pending"

      # With nil record_id to clear selection
      push_record_url(socket, nil,
        base_path: "/invoices",
        filters: %{status: "open"}
      )
      # => push_patch to "/invoices?status=open"
  """
  @spec push_record_url(Phoenix.LiveView.Socket.t(), String.t() | nil, keyword()) ::
          Phoenix.LiveView.Socket.t()
  def push_record_url(socket, record_id, opts) do
    base_path = Keyword.fetch!(opts, :base_path)
    filters = Keyword.get(opts, :filters, %{})
    record_path_fn = Keyword.get(opts, :record_path_fn)

    path =
      cond do
        is_nil(record_id) ->
          base_path

        is_function(record_path_fn, 1) ->
          record_path_fn.(record_id)

        true ->
          "#{base_path}/#{record_id}"
      end

    path_with_query = build_path_with_query(path, filters)
    push_patch(socket, to: path_with_query, replace: Keyword.get(opts, :replace, false))
  end

  @doc """
  Parse filters from URL params with defaults.

  ## Examples

      parse_filters(params, %{status: "pending", page: 1})
      # => %{status: "open", page: 1} (status from params, page from default)
  """
  @spec parse_filters(map(), map()) :: map()
  def parse_filters(params, defaults) do
    Enum.reduce(defaults, %{}, fn {key, default}, acc ->
      string_key = to_string(key)
      value = Map.get(params, string_key, default)
      Map.put(acc, key, value)
    end)
  end

  @doc """
  Build a query string from a filter map.

  Filters out nil and empty string values.

  ## Examples

      build_query_string(%{status: "pending", search: "", page: nil})
      # => "status=pending"
  """
  @spec build_query_string(map()) :: String.t()
  def build_query_string(filters) do
    filters
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
    |> Enum.map_join("&", fn {k, v} -> "#{k}=#{URI.encode_www_form(to_string(v))}" end)
  end

  @doc """
  Build a path with query string from a filter map.

  ## Examples

      build_path_with_query("/invoices", %{status: "open"})
      # => "/invoices?status=open"

      build_path_with_query("/invoices", %{})
      # => "/invoices"
  """
  @spec build_path_with_query(String.t(), map()) :: String.t()
  def build_path_with_query(path, filters) do
    query = build_query_string(filters)

    if query == "" do
      path
    else
      "#{path}?#{query}"
    end
  end

  @doc """
  Format sort field and direction for URL parameter.

  ## Examples

      format_sort("name", :asc)
      # => "name:asc"
  """
  def format_sort(field, dir), do: "#{field}:#{dir}"

  @doc """
  Format visible columns for URL parameter.

  Returns nil if columns match the config module's defaults (to keep URLs clean).

  ## Examples

      format_columns(["name", "email"], MyConfig)
      # => "name,email"

      format_columns(default_columns, MyConfig)
      # => nil
  """
  def format_columns(column_ids, config_module) do
    if column_ids == config_module.default_visible_columns() do
      nil
    else
      Enum.join(column_ids, ",")
    end
  end

  @doc """
  Parse common list page URL parameters into socket assigns.

  Handles sort, visible_columns, group_by, page, and filters.

  `filter_spec` is a keyword list mapping filter assign keys to URL param names,
  with optional type parsing:

      [search: "q", status: "status", date_from: {"from", :date}]

  Each entry is either `{filter_key, url_param}` (default: string, empty string default)
  or `{filter_key, {url_param, :date}}` (parsed via `Parsing.parse_date`).
  """
  def parse_list_params(socket, params, config_module, filter_spec, id_filters \\ []) do
    alias BackfillWeb.Helpers.ListPage.Parsing
    alias BackfillWeb.ListViewConfig

    {sort_field, sort_dir} = ListViewConfig.parse_sort(config_module, params["sort"])
    visible_columns = ListViewConfig.parse_visible_columns(config_module, params["cols"])

    group_by = params["group"]
    group_by = if group_by == "", do: nil, else: group_by

    filters =
      Enum.into(filter_spec, %{}, fn
        {key, {url_param, :date}} ->
          {key, Parsing.parse_date(params[url_param])}

        {key, url_param} ->
          {key, params[url_param] || ""}
      end)

    import Phoenix.Component, only: [assign: 3]

    Enum.reduce(id_filters, socket, fn {param, key}, acc ->
      value = params[Atom.to_string(param)]
      assign(acc, key, if(value == "", do: nil, else: value))
    end)
    |> assign(:page_title, default_page_title(socket))
    |> assign(:sort_field, sort_field)
    |> assign(:sort_dir, sort_dir)
    |> assign(:visible_columns, visible_columns)
    |> assign(:group_by, group_by)
    |> assign(:filters, filters)
    |> assign(:page, Parsing.parse_page(params["page"]))
  end

  defp default_page_title(socket) do
    case Map.get(socket.assigns, :current_page) do
      page when is_atom(page) ->
        page
        |> Atom.to_string()
        |> Macro.camelize()
        |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")

      _ ->
        Map.get(socket.assigns, :page_title)
    end
  end

  @doc """
  Build URL query params map from socket assigns for list pages.

  Returns a map suitable for `~p` sigil interpolation. Uses `maybe_put`
  to omit empty/nil values for clean URLs.

  `filter_spec` must match what was passed to `parse_list_params/4`.
  """
  def build_list_params(socket, config_module, filter_spec) do
    alias BackfillWeb.Helpers.ListPage.Parsing
    import Backfill.MapUtils, only: [maybe_put: 3]

    base =
      %{}
      |> maybe_put("sort", format_sort(socket.assigns.sort_field, socket.assigns.sort_dir))
      |> maybe_put("cols", format_columns(socket.assigns.visible_columns, config_module))
      |> maybe_put("group", socket.assigns.group_by)
      |> maybe_put("page", if(socket.assigns.page > 1, do: socket.assigns.page))

    Enum.reduce(filter_spec, base, fn
      {key, {url_param, :date}}, acc ->
        maybe_put(acc, url_param, Parsing.format_date_param(socket.assigns.filters[key]))

      {key, url_param}, acc ->
        maybe_put(acc, url_param, socket.assigns.filters[key])
    end)
  end
end
