# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.Sorting do
  @moduledoc """
  Smart sorting based on record status for list views.

  Implements the pattern where pending/actionable items are sorted
  oldest-first (to work through the queue chronologically), while
  completed/posted items are sorted newest-first (to view recent activity).

  ## Usage

      import BackfillWeb.Helpers.ListPage.Sorting

      # Get default direction when status filter changes
      socket
      |> assign(:sort_direction, default_direction_for_status(status, :pending))

      # Apply smart sort in handle_event
      def handle_event("filter_change", %{"status" => status}, socket) do
        {:noreply, apply_status_sort(socket, status, :pending)}
      end
  """

  @doc """
  Returns the default sort direction based on status.

  - Pending/actionable statuses: `:asc` (oldest first - work through queue)
  - Completed/posted statuses: `:desc` (newest first - view recent activity)

  The `pending_status` argument specifies which status value is considered
  "pending" (e.g., "pending", "open", "draft").

  ## Examples

      default_direction_for_status("pending", "pending")
      # => :asc

      default_direction_for_status("posted", "pending")
      # => :desc

      default_direction_for_status("open", "open")
      # => :asc
  """
  @spec default_direction_for_status(String.t() | atom(), String.t() | atom()) :: :asc | :desc
  def default_direction_for_status(status, pending_status) when is_atom(pending_status) do
    default_direction_for_status(status, to_string(pending_status))
  end

  def default_direction_for_status(status, pending_status) when is_atom(status) do
    default_direction_for_status(to_string(status), pending_status)
  end

  def default_direction_for_status(status, pending_status) do
    if status == pending_status do
      :asc
    else
      :desc
    end
  end

  @doc """
  Apply smart sort when status filter changes.

  Updates the socket's `:sort_direction` assign based on the new status,
  optionally also updating the `:sort_field` to a specified field.

  ## Options

  - `:sort_field` - The field to sort by (default: uses existing socket assign)
  - `:pending_status` - Status value considered "pending" (default: "pending")

  ## Examples

      # Basic usage - updates sort_direction based on status
      apply_status_sort(socket, "pending")
      # => socket with sort_direction: :asc

      apply_status_sort(socket, "posted")
      # => socket with sort_direction: :desc

      # With custom pending status
      apply_status_sort(socket, "open", pending_status: "open")
      # => socket with sort_direction: :asc

      # Also set sort field
      apply_status_sort(socket, "pending", sort_field: "date")
      # => socket with sort_field: "date", sort_direction: :asc
  """
  @spec apply_status_sort(Phoenix.LiveView.Socket.t(), String.t() | atom(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def apply_status_sort(socket, status, opts \\ []) do
    pending_status = Keyword.get(opts, :pending_status, "pending")
    direction = default_direction_for_status(status, pending_status)

    socket = Phoenix.Component.assign(socket, :sort_direction, direction)

    case Keyword.get(opts, :sort_field) do
      nil -> socket
      field -> Phoenix.Component.assign(socket, :sort_field, field)
    end
  end

  @doc """
  Toggle sort direction for a field.

  If clicking the same field, toggles direction.
  If clicking a different field, defaults to `:desc`.

  ## Examples

      toggle_sort_direction("date", "date", :asc)
      # => :desc

      toggle_sort_direction("amount", "date", :asc)
      # => :desc
  """
  @spec toggle_sort_direction(String.t(), String.t(), :asc | :desc) :: :asc | :desc
  def toggle_sort_direction(new_field, current_field, current_dir) do
    if new_field == current_field do
      if current_dir == :desc, do: :asc, else: :desc
    else
      :desc
    end
  end
end
