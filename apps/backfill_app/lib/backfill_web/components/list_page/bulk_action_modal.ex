# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.BulkActionModal do
  @moduledoc """
  Confirmation modal for destructive bulk actions.

  Shows a list of affected records (or count if >10) and requires
  user confirmation before proceeding with the action.

  ## Usage

      <BulkActionModal.bulk_action_modal
        :if={@show_bulk_modal}
        action={@pending_bulk_action}
        selected_records={@selected_records}
        on_confirm="confirm_bulk_action"
        on_cancel="cancel_bulk_action"
      />
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  # ============================================================================
  # Bulk Action Modal Component
  # ============================================================================

  @doc """
  Renders a confirmation modal for bulk actions.
  """
  attr(:action, :string, required: true, doc: "Action name (e.g., 'void', 'delete')")

  attr(:action_label, :string,
    default: nil,
    doc: "Custom action label (defaults to capitalized action)"
  )

  attr(:selected_records, :list, required: true, doc: "List of affected records")

  attr(:record_display_fn, :any,
    default: nil,
    doc: "Function to display record (fn record -> string)"
  )

  attr(:on_confirm, :string, required: true, doc: "Event for confirm button")
  attr(:on_cancel, :string, required: true, doc: "Event for cancel button")
  attr(:dangerous?, :boolean, default: true, doc: "Whether this is a destructive action")
  attr(:max_display, :integer, default: 10, doc: "Max records to show in list")

  def bulk_action_modal(assigns) do
    record_count = length(assigns.selected_records)
    display_records = Enum.take(assigns.selected_records, assigns.max_display)
    overflow_count = record_count - length(display_records)
    action_label = assigns.action_label || String.capitalize(assigns.action)

    assigns =
      assigns
      |> assign(:record_count, record_count)
      |> assign(:display_records, display_records)
      |> assign(:overflow_count, overflow_count)
      |> assign(:action_label, action_label)

    ~H"""
    <div class="fixed inset-0 z-50 flex items-center justify-center p-4">
      <%!-- Backdrop --%>
      <div
        class="absolute inset-0 bg-base-300/70"
        phx-click={@on_cancel}
      ></div>

      <%!-- Modal --%>
      <div class="relative bg-base-100 rounded-xl shadow-2xl w-full max-w-md overflow-hidden">
        <%!-- Header --%>
        <div class={[
          "px-6 py-4 border-b border-neutral",
          @dangerous? && "bg-error/10"
        ]}>
          <div class="flex items-center gap-3">
            <%= if @dangerous? do %>
              <div class="p-2 bg-error/20 rounded-full">
                <.icon name="hero-exclamation-triangle" class="size-6 text-error" />
              </div>
            <% else %>
              <div class="p-2 bg-primary/20 rounded-full">
                <.icon name="hero-information-circle" class="size-6 text-primary" />
              </div>
            <% end %>
            <div>
              <h3 class="text-lg font-semibold text-base-content">
                {@action_label} {@record_count} {pluralize("record", @record_count)}?
              </h3>
              <p class="text-sm text-base-content/60">
                This action <%= if @dangerous?, do: "cannot be undone", else: "will be applied to all selected records" %>.
              </p>
            </div>
          </div>
        </div>

        <%!-- Content --%>
        <div class="px-6 py-4 max-h-64 overflow-y-auto">
          <p class="text-sm text-base-content/70 mb-3">
            The following {pluralize("record", @record_count)} will be affected:
          </p>
          <ul class="space-y-1">
            <%= for record <- @display_records do %>
              <li class="flex items-center gap-2 text-sm text-base-content py-1 px-2 bg-base-200/50 rounded">
                <.icon name="hero-document" class="size-4 text-base-content/40" />
                <span class="truncate">
                  <%= if @record_display_fn do %>
                    {@record_display_fn.(record)}
                  <% else %>
                    {get_record_display(record)}
                  <% end %>
                </span>
              </li>
            <% end %>
          </ul>
          <%= if @overflow_count > 0 do %>
            <p class="text-sm text-base-content/50 mt-2 italic">
              ...and {@overflow_count} more
            </p>
          <% end %>
        </div>

        <%!-- Footer --%>
        <div class="px-6 py-4 border-t border-neutral bg-base-200/30 flex justify-end gap-3">
          <button
            type="button"
            phx-click={@on_cancel}
            class="btn btn-ghost"
          >
            Cancel
          </button>
          <button
            type="button"
            phx-click={@on_confirm}
            class={[
              "btn",
              @dangerous? && "btn-error",
              !@dangerous? && "btn-primary"
            ]}
          >
            {@action_label} {@record_count} {pluralize("record", @record_count)}
          </button>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Input Bulk Action Modal
  # ============================================================================

  @doc """
  Renders a modal for bulk actions that require user input (e.g., account selection).

  The inner content is provided via the `:inner_block` slot.
  """
  attr(:action, :string, required: true, doc: "Action name")

  attr(:action_label, :string,
    default: nil,
    doc: "Custom action label (defaults to capitalized action)"
  )

  attr(:selected_records, :list, required: true, doc: "List of affected records")
  attr(:on_confirm, :string, required: true, doc: "Event for confirm button")
  attr(:on_cancel, :string, required: true, doc: "Event for cancel button")
  attr(:confirm_disabled, :boolean, default: true, doc: "Whether the confirm button is disabled")
  attr(:max_display, :integer, default: 10, doc: "Max records to show in list")

  attr(:record_display_fn, :any,
    default: nil,
    doc: "Function to display record (fn record -> string)"
  )

  slot(:inner_block, required: true, doc: "Custom content (e.g., account selector)")

  def input_bulk_action_modal(assigns) do
    record_count = length(assigns.selected_records)
    display_records = Enum.take(assigns.selected_records, assigns.max_display)
    overflow_count = record_count - length(display_records)
    action_label = assigns.action_label || String.capitalize(assigns.action)

    assigns =
      assigns
      |> assign(:record_count, record_count)
      |> assign(:display_records, display_records)
      |> assign(:overflow_count, overflow_count)
      |> assign(:action_label, action_label)

    ~H"""
    <div class="fixed inset-0 z-50 flex items-center justify-center p-4">
      <%!-- Backdrop --%>
      <div
        class="absolute inset-0 bg-base-300/70"
        phx-click={@on_cancel}
      ></div>

      <%!-- Modal --%>
      <div class="relative bg-base-100 rounded-xl shadow-2xl w-full max-w-md overflow-hidden">
        <%!-- Header --%>
        <div class="px-6 py-4 border-b border-neutral">
          <div class="flex items-center gap-3">
            <div class="p-2 bg-primary/20 rounded-full">
              <.icon name="hero-pencil-square" class="size-6 text-primary" />
            </div>
            <div>
              <h3 class="text-lg font-semibold text-base-content">
                {@action_label}
              </h3>
              <p class="text-sm text-base-content/60">
                Apply to {@record_count} selected {pluralize("record", @record_count)}
              </p>
            </div>
          </div>
        </div>

        <%!-- Input Content --%>
        <div class="px-6 py-4">
          {render_slot(@inner_block)}
        </div>

        <%!-- Affected Records --%>
        <div class="px-6 py-3 max-h-32 overflow-y-auto border-t border-neutral bg-base-200/20">
          <p class="text-xs text-base-content/50 mb-2">Affected records:</p>
          <ul class="space-y-1">
            <%= for record <- @display_records do %>
              <li class="flex items-center gap-2 text-xs text-base-content/70 py-0.5">
                <.icon name="hero-document" class="size-3 text-base-content/30" />
                <span class="truncate">
                  <%= if @record_display_fn do %>
                    {@record_display_fn.(record)}
                  <% else %>
                    {get_record_display(record)}
                  <% end %>
                </span>
              </li>
            <% end %>
          </ul>
          <%= if @overflow_count > 0 do %>
            <p class="text-xs text-base-content/40 mt-1 italic">
              ...and {@overflow_count} more
            </p>
          <% end %>
        </div>

        <%!-- Footer --%>
        <div class="px-6 py-4 border-t border-neutral bg-base-200/30 flex justify-end gap-3">
          <button
            type="button"
            phx-click={@on_cancel}
            class="btn btn-ghost"
          >
            Cancel
          </button>
          <button
            type="button"
            phx-click={@on_confirm}
            disabled={@confirm_disabled}
            class="btn btn-primary disabled:opacity-50"
          >
            {@action_label} {@record_count} {pluralize("record", @record_count)}
          </button>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Simple Confirmation Modal
  # ============================================================================

  @doc """
  A simpler confirmation modal without record listing.
  """
  attr(:title, :string, required: true, doc: "Modal title")
  attr(:message, :string, required: true, doc: "Confirmation message")
  attr(:confirm_label, :string, default: "Confirm", doc: "Confirm button label")
  attr(:on_confirm, :string, required: true)
  attr(:on_cancel, :string, required: true)
  attr(:dangerous?, :boolean, default: false)

  def confirm_modal(assigns) do
    ~H"""
    <div class="fixed inset-0 z-50 flex items-center justify-center p-4">
      <div class="absolute inset-0 bg-base-300/70" phx-click={@on_cancel}></div>

      <div class="relative bg-base-100 rounded-xl shadow-2xl w-full max-w-sm overflow-hidden">
        <div class="px-6 py-4">
          <h3 class="text-lg font-semibold text-base-content mb-2">{@title}</h3>
          <p class="text-sm text-base-content/70">{@message}</p>
        </div>

        <div class="px-6 py-4 border-t border-neutral bg-base-200/30 flex justify-end gap-3">
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost btn-sm">
            Cancel
          </button>
          <button
            type="button"
            phx-click={@on_confirm}
            class={["btn btn-sm", @dangerous? && "btn-error", !@dangerous? && "btn-primary"]}
          >
            {@confirm_label}
          </button>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp get_record_display(record) when is_map(record) do
    # Try common display fields
    Map.get(record, :display_id) ||
      Map.get(record, :document_number) ||
      Map.get(record, :name) ||
      Map.get(record, :email) ||
      Map.get(record, :title) ||
      truncate_id(Map.get(record, :id))
  end

  defp get_record_display(record), do: to_string(record)

  defp truncate_id(nil), do: "Unknown"
  defp truncate_id(id) when is_binary(id), do: String.slice(id, 0, 8) <> "..."
  defp truncate_id(id), do: to_string(id)

  defp pluralize(word, 1), do: word
  defp pluralize(word, _), do: word <> "s"
end
