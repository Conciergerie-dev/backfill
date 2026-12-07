# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AccountRegisterLive.RegisterSavedViews do
  @moduledoc """
  Saved view event handlers and helpers for AccountRegisterLive.

  All public handle_* functions accept `(params, socket)` and return
  `{:noreply, socket}` — intended to be called from
  `AccountRegisterLive.handle_event/3`.
  """
  import Phoenix.LiveView, only: [put_flash: 3, push_patch: 2]
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Domains.Platform
  alias BackfillWeb.AccountRegisterLive.Data

  @scope :account_register

  # ============================================================================
  # Event Handlers
  # ============================================================================

  def handle_load_saved_view(%{"id" => view_id}, socket) do
    case Enum.find(socket.assigns.saved_views, &(&1.id == view_id)) do
      nil ->
        {:noreply, put_flash(socket, :error, "View not found")}

      view ->
        params = filters_to_url_params(view.filters, socket)

        {:noreply, socket |> assign(:selected_view_id, view_id) |> push_patch(to: params)}
    end
  end

  def handle_clear_saved_view(_, socket) do
    url =
      Data.register_url(socket, %{
        start_date: socket.assigns.start_date,
        end_date: socket.assigns.end_date,
        page: 1
      })

    {:noreply,
     socket
     |> assign(:selected_view_id, nil)
     |> push_patch(to: url)}
  end

  def handle_open_save_view_modal(_, socket) do
    {:noreply, assign(socket, :show_save_modal, true)}
  end

  def handle_close_save_view_modal(_, socket) do
    {:noreply, assign(socket, :show_save_modal, false)}
  end

  def handle_save_current_view(params, socket) do
    name = Map.get(params, "name", "") |> String.trim()
    description = Map.get(params, "description", "") |> String.trim()
    is_default = Map.get(params, "is_default") == "true"

    if name == "" do
      {:noreply, put_flash(socket, :error, "View name is required")}
    else
      filters = current_filters_to_map(socket.assigns)

      attrs = %{
        tenant_id: socket.assigns.tenant.id,
        scope: @scope,
        name: name,
        description: if(description == "", do: nil, else: description),
        filters: filters,
        is_default: is_default
      }

      case Platform.create_saved_view(attrs,
             tenant: socket.assigns.tenant.id,
             actor: socket.assigns[:actor]
           ) do
        {:ok, view} ->
          {:noreply,
           socket
           |> assign(:show_save_modal, false)
           |> assign(:selected_view_id, view.id)
           |> load_saved_views()
           |> put_flash(:success, "View \"#{name}\" saved")}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Could not save view. Name may already exist.")}
      end
    end
  end

  def handle_delete_saved_view(%{"id" => view_id}, socket) do
    case Platform.get_saved_view(view_id,
           tenant: socket.assigns.tenant.id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, view} ->
        case Platform.destroy_saved_view(view,
               tenant: socket.assigns.tenant.id,
               actor: socket.assigns[:actor]
             ) do
          :ok ->
            selected_view_id =
              if socket.assigns.selected_view_id == view_id,
                do: nil,
                else: socket.assigns.selected_view_id

            {:noreply,
             socket
             |> assign(:selected_view_id, selected_view_id)
             |> load_saved_views()
             |> put_flash(:success, "View deleted")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not delete view")}
        end

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "View not found")}
    end
  end

  # ============================================================================
  # Public Helpers (called from mount / handle_params)
  # ============================================================================

  def load_saved_views(socket) do
    tenant_id = socket.assigns.tenant.id

    views =
      case Platform.list_saved_views_for_scope(@scope,
             tenant: tenant_id,
             actor: socket.assigns[:actor]
           ) do
        {:ok, views} -> views
        _ -> []
      end

    assign(socket, :saved_views, views)
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp current_filters_to_map(assigns) do
    %{
      "start_date" => date_to_string(assigns.start_date),
      "end_date" => date_to_string(assigns.end_date),
      "status_filter" => assigns.status_filter,
      "sort_order" => to_string(assigns.sort_order)
    }
    |> Enum.reject(fn {_k, v} -> v == "" or is_nil(v) end)
    |> Map.new()
  end

  defp filters_to_url_params(filters, socket) do
    params = %{
      start_date: Data.parse_date(filters["start_date"]),
      end_date: Data.parse_date(filters["end_date"]),
      page: 1
    }

    socket =
      case filters["status_filter"] do
        s when s in ["posted", "draft", "reversed"] ->
          assign(socket, :status_filter, s)

        _ ->
          assign(socket, :status_filter, "")
      end

    socket =
      case filters["sort_order"] do
        "asc" -> assign(socket, :sort_order, :asc)
        _ -> assign(socket, :sort_order, :desc)
      end

    Data.register_url(socket, params)
  end

  defp date_to_string(%Date{} = date), do: Date.to_iso8601(date)
  defp date_to_string(_), do: nil
end
