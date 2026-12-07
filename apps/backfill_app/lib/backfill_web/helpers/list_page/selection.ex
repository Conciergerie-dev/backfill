# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.Selection do
  @moduledoc """
  Bulk selection behaviors with detail pane integration.

  Handles auto-closing the detail pane when entering bulk selection mode
  (multiple items selected), providing a consistent UX across all list views.

  ## Usage

      import BackfillWeb.Helpers.ListPage.Selection

      def handle_event("toggle_select", %{"id" => id}, socket) do
        {:noreply, toggle_selection(socket, id)}
      end

      def handle_event("select_all", _params, socket) do
        all_ids = get_all_record_ids(socket)
        {:noreply, select_all(socket, all_ids)}
      end
  """

  import Phoenix.Component, only: [assign: 3]

  @doc """
  Toggle selection of a single record.

  When the result would be multiple selections, auto-closes the detail pane.

  ## Options

  - `:selected_ids_key` - Socket assign key for selected IDs (default: `:selected_ids`)
  - `:selected_id_key` - Socket assign key for detail pane ID (default: `:selected_id`)
  - `:selected_record_key` - Socket assign key for detail record (default: `:selected_record`)
  - `:on_close_detail` - Function called when detail pane should close (default: nil)

  ## Examples

      # Basic usage with defaults
      toggle_selection(socket, "record-123")

      # Custom assign keys
      toggle_selection(socket, "txn-123",
        selected_ids_key: :selected_ids,
        selected_id_key: :selected_transaction_id,
        selected_record_key: :selected_transaction
      )
  """
  @spec toggle_selection(Phoenix.LiveView.Socket.t(), String.t(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def toggle_selection(socket, id, opts \\ []) do
    selected_ids_key = Keyword.get(opts, :selected_ids_key, :selected_ids)
    selected_ids = Map.get(socket.assigns, selected_ids_key, MapSet.new())

    updated_ids =
      if MapSet.member?(selected_ids, id) do
        MapSet.delete(selected_ids, id)
      else
        MapSet.put(selected_ids, id)
      end

    socket
    |> assign(selected_ids_key, updated_ids)
    |> maybe_close_detail_pane(updated_ids, opts)
  end

  @doc """
  Toggle all selections - if all are selected, deselect all; otherwise select all.

  ## Options

  Same as `toggle_selection/3`

  ## Examples

      all_ids = Enum.map(records, & &1.id)
      toggle_select_all(socket, all_ids)
  """
  @spec toggle_select_all(Phoenix.LiveView.Socket.t(), list(String.t()), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def toggle_select_all(socket, all_ids, opts \\ []) do
    selected_ids_key = Keyword.get(opts, :selected_ids_key, :selected_ids)
    selected_ids = Map.get(socket.assigns, selected_ids_key, MapSet.new())

    visible_ids = MapSet.new(all_ids)

    updated_ids =
      if MapSet.subset?(visible_ids, selected_ids) do
        MapSet.new()
      else
        visible_ids
      end

    socket
    |> assign(selected_ids_key, updated_ids)
    |> maybe_close_detail_pane(updated_ids, opts)
  end

  @doc """
  Select all provided IDs.

  ## Options

  Same as `toggle_selection/3`

  ## Examples

      all_ids = Enum.map(records, & &1.id)
      select_all(socket, all_ids)
  """
  @spec select_all(Phoenix.LiveView.Socket.t(), list(String.t()), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def select_all(socket, ids, opts \\ []) do
    selected_ids_key = Keyword.get(opts, :selected_ids_key, :selected_ids)
    updated_ids = MapSet.new(ids)

    socket
    |> assign(selected_ids_key, updated_ids)
    |> maybe_close_detail_pane(updated_ids, opts)
  end

  @doc """
  Clear all selections.

  ## Options

  - `:selected_ids_key` - Socket assign key for selected IDs (default: `:selected_ids`)

  ## Examples

      clear_selection(socket)
  """
  @spec clear_selection(Phoenix.LiveView.Socket.t(), keyword()) :: Phoenix.LiveView.Socket.t()
  def clear_selection(socket, opts \\ []) do
    selected_ids_key = Keyword.get(opts, :selected_ids_key, :selected_ids)
    assign(socket, selected_ids_key, MapSet.new())
  end

  @doc """
  Check if entering bulk selection mode (multiple items selected).

  Useful for conditionally showing bulk action UI.
  """
  @spec bulk_mode?(Phoenix.LiveView.Socket.t(), keyword()) :: boolean()
  def bulk_mode?(socket, opts \\ []) do
    selected_ids_key = Keyword.get(opts, :selected_ids_key, :selected_ids)
    selected_ids = Map.get(socket.assigns, selected_ids_key, MapSet.new())
    MapSet.size(selected_ids) > 1
  end

  # Private: Close detail pane when multiple items selected
  defp maybe_close_detail_pane(socket, updated_ids, opts) do
    selected_id_key = Keyword.get(opts, :selected_id_key, :selected_id)
    selected_record_key = Keyword.get(opts, :selected_record_key, :selected_record)
    on_close_detail = Keyword.get(opts, :on_close_detail)

    has_detail_open = Map.get(socket.assigns, selected_id_key) != nil
    entering_bulk_mode = MapSet.size(updated_ids) > 1

    if has_detail_open and entering_bulk_mode do
      socket =
        socket
        |> assign(selected_id_key, nil)
        |> assign(selected_record_key, nil)

      # Call optional callback for URL updates etc.
      if is_function(on_close_detail, 1) do
        on_close_detail.(socket)
      else
        socket
      end
    else
      socket
    end
  end
end
