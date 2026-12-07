# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.BulkActions do
  @moduledoc """
  Shared bulk action event handling for list views.

  Provides reusable functions for the confirm/cancel/execute flow
  that is common across all canonical LiveViews.

  ## Usage

      import BackfillWeb.Helpers.ListPage.BulkActions

      def handle_event("confirm_bulk_action", _params, socket) do
        {:noreply, confirm_bulk_action(socket, &execute_bulk_action/3)}
      end

      def handle_event("cancel_bulk_action", _params, socket) do
        {:noreply, cancel_bulk_action(socket)}
      end
  """

  import Phoenix.Component, only: [assign: 3]

  @doc """
  Opens the bulk action confirmation modal.

  Finds selected records from the records list and sets up modal state.

  ## Options

  - `:records_key` - Socket assign key for the records list (required)
  - `:actions` - List of action definitions for dangerous? checking (optional)
  - `:extra_assigns` - Additional assigns to set when opening modal (optional, map)
  """
  @spec open_bulk_modal(Phoenix.LiveView.Socket.t(), String.t(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def open_bulk_modal(socket, action_id, opts) do
    records_key = Keyword.fetch!(opts, :records_key)
    actions = Keyword.get(opts, :actions, [])
    extra_assigns = Keyword.get(opts, :extra_assigns, %{})
    execute_fn = Keyword.get(opts, :execute_fn)

    selected_records =
      socket.assigns
      |> Map.get(records_key, [])
      |> Enum.filter(&MapSet.member?(socket.assigns.selected_ids, &1.id))

    action_def = Enum.find(actions, &(&1.id == action_id))

    needs_modal =
      actions == [] || (action_def && (action_def[:dangerous?] || action_def[:requires_input?]))

    socket = Enum.reduce(extra_assigns, socket, fn {k, v}, s -> assign(s, k, v) end)

    if needs_modal do
      socket
      |> assign(:show_bulk_modal, true)
      |> assign(:pending_bulk_action, action_id)
      |> assign(:selected_records_for_modal, selected_records)
    else
      socket
      |> execute_fn.(action_id, selected_records)
      |> assign(:selected_ids, MapSet.new())
    end
  end

  @doc """
  Confirms and executes the pending bulk action.

  Calls the provided `execute_fn` with `(socket, action_id, records)`,
  then clears all bulk action state.

  ## Options

  - `:extra_reset` - Additional assigns to reset (map of key => value)
  """
  @spec confirm_bulk_action(Phoenix.LiveView.Socket.t(), function(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def confirm_bulk_action(socket, execute_fn, opts \\ []) do
    action = socket.assigns.pending_bulk_action
    records = socket.assigns.selected_records_for_modal

    socket = execute_fn.(socket, action, records)

    socket =
      socket
      |> assign(:show_bulk_modal, false)
      |> assign(:pending_bulk_action, nil)
      |> assign(:selected_records_for_modal, [])
      |> assign(:selected_ids, MapSet.new())

    extra_reset = Keyword.get(opts, :extra_reset, %{})
    Enum.reduce(extra_reset, socket, fn {k, v}, s -> assign(s, k, v) end)
  end

  @doc """
  Cancels the pending bulk action and clears modal state.

  ## Options

  - `:extra_reset` - Additional assigns to reset (map of key => value)
  """
  @spec cancel_bulk_action(Phoenix.LiveView.Socket.t(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def cancel_bulk_action(socket, opts \\ []) do
    socket =
      socket
      |> assign(:show_bulk_modal, false)
      |> assign(:pending_bulk_action, nil)
      |> assign(:selected_records_for_modal, [])

    extra_reset = Keyword.get(opts, :extra_reset, %{})
    Enum.reduce(extra_reset, socket, fn {k, v}, s -> assign(s, k, v) end)
  end
end
