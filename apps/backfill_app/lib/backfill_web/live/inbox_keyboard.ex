# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxKeyboard do
  @moduledoc """
  Helper functions for inbox-style keyboard navigation.

  Import this into LiveViews that use the InboxPane component to handle
  keyboard events for navigation.

  ## Usage

      defmodule MyLive do
        use BackfillWeb, :live_view
        import BackfillWeb.InboxKeyboard

        def handle_event("inbox_keydown", params, socket) do
          handle_inbox_keydown(socket, params,
            items: socket.assigns.invoices,
            selected_id: socket.assigns.selected_id,
            on_select: fn socket, id -> select_invoice(socket, id) end,
            on_clear: fn socket -> clear_selection(socket) end
          )
        end
      end
  """

  @doc """
  Handle keyboard events for inbox navigation.

  ## Options

  - `:items` - List of items to navigate (must have `.id` field)
  - `:selected_id` - Currently selected item ID (or nil)
  - `:on_select` - Function `(socket, id) -> socket` called when selecting an item
  - `:on_clear` - Function `(socket) -> socket` called when clearing selection
  - `:on_toggle_shortcuts` - Optional function `(socket) -> socket` for toggling shortcuts modal

  ## Returns

  `{:noreply, socket}` tuple suitable for LiveView event handler return.
  """
  def handle_inbox_keydown(socket, %{"key" => key}, opts) do
    items = Keyword.fetch!(opts, :items)
    selected_id = Keyword.fetch!(opts, :selected_id)
    on_select = Keyword.fetch!(opts, :on_select)
    on_clear = Keyword.fetch!(opts, :on_clear)
    on_toggle_shortcuts = Keyword.get(opts, :on_toggle_shortcuts, &default_toggle_shortcuts/1)

    socket =
      case key do
        k when k in ["ArrowDown", "j"] ->
          select_next(socket, items, selected_id, on_select)

        k when k in ["ArrowUp", "k"] ->
          select_prev(socket, items, selected_id, on_select)

        "Enter" ->
          if is_nil(selected_id) and items != [] do
            first = List.first(items)
            on_select.(socket, first.id)
          else
            socket
          end

        "Escape" ->
          on_clear.(socket)

        "?" ->
          on_toggle_shortcuts.(socket)

        _ ->
          socket
      end

    {:noreply, socket}
  end

  @doc """
  Handle keyboard events for a list page that already has a detail pane open.

  This intentionally only handles detail-pane navigation keys. Unlike
  `handle_inbox_keydown/3`, ArrowDown does not select the first row when no
  record is selected.
  """
  def handle_detail_keydown(socket, %{"key" => key}, opts) do
    items = Keyword.fetch!(opts, :items)
    selected_id = Keyword.fetch!(opts, :selected_id)
    on_select = Keyword.fetch!(opts, :on_select)
    on_clear = Keyword.fetch!(opts, :on_clear)

    socket =
      case key do
        "ArrowDown" ->
          if selected_id, do: select_next(socket, items, selected_id, on_select), else: socket

        "ArrowUp" ->
          if selected_id, do: select_prev(socket, items, selected_id, on_select), else: socket

        "Escape" ->
          on_clear.(socket)

        _ ->
          socket
      end

    {:noreply, socket}
  end

  @doc """
  Select the next item in the list.
  """
  def select_next(socket, items, nil, on_select) do
    case items do
      [first | _] -> on_select.(socket, first.id)
      [] -> socket
    end
  end

  def select_next(socket, items, current_id, on_select) do
    ids = Enum.map(items, & &1.id)

    case Enum.find_index(ids, &(&1 == current_id)) do
      nil ->
        socket

      idx when idx < length(ids) - 1 ->
        on_select.(socket, Enum.at(ids, idx + 1))

      _ ->
        socket
    end
  end

  @doc """
  Select the previous item in the list.
  """
  def select_prev(socket, _items, nil, _on_select) do
    socket
  end

  def select_prev(socket, items, current_id, on_select) do
    ids = Enum.map(items, & &1.id)

    case Enum.find_index(ids, &(&1 == current_id)) do
      nil ->
        socket

      idx when idx > 0 ->
        on_select.(socket, Enum.at(ids, idx - 1))

      _ ->
        socket
    end
  end

  defp default_toggle_shortcuts(socket) do
    Phoenix.Component.assign(socket, :show_shortcuts, !socket.assigns[:show_shortcuts])
  end
end
