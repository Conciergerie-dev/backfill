# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.SavedViews do
  @moduledoc """
  Reusable saved views UI component for filter persistence.

  Provides a dropdown selector for loading saved views and a modal for saving
  the current filter configuration. Used across DocumentLive, LedgerExplorerLive,
  and canonical record pages.
  """
  use Phoenix.Component
  import BackfillWeb.CoreComponents

  @doc """
  Renders a saved view selector dropdown with save/load functionality.

  ## Attributes

  - `scope` - The SavedView scope (e.g., `:documents`, `:ledger_entries`)
  - `saved_views` - List of SavedView records for the current scope
  - `selected_view_id` - Currently selected view ID (or nil)
  - `show_save_modal` - Whether the save modal is open (default false)
  - `save_form` - Form for the save modal (optional)

  ## Events

  Parent LiveView must handle these events:
  - `"load_saved_view"` with `%{"id" => view_id}` - Load a saved view
  - `"clear_saved_view"` - Clear the current selection
  - `"open_save_view_modal"` - Open the save modal
  - `"close_save_view_modal"` - Close the save modal
  - `"save_current_view"` with `%{"name" => name, "description" => desc}` - Save current filters
  - `"delete_saved_view"` with `%{"id" => view_id}` - Delete a saved view
  """
  attr(:scope, :atom, required: true)
  attr(:saved_views, :list, default: [])
  attr(:selected_view_id, :string, default: nil)
  attr(:show_save_modal, :boolean, default: false)
  attr(:save_form, :any, default: nil)
  attr(:class, :string, default: nil)
  attr(:compact, :boolean, default: false)

  def saved_view_selector(assigns) do
    title = selected_view_name(assigns.saved_views, assigns.selected_view_id) || "Saved Views"

    chevron_class =
      if assigns.compact do
        "size-3 hidden md:block"
      else
        "size-3"
      end

    assigns =
      assigns
      |> assign(:button_title, title)
      |> assign(:chevron_class, chevron_class)

    ~H"""
    <div class={["relative", @class]}>
      <%!-- Dropdown Button --%>
      <div class="dropdown dropdown-end">
        <div
          tabindex="0"
          role="button"
          title={@button_title}
          class={[
            "btn btn-sm gap-2",
            @compact && "px-2 md:px-3",
            @selected_view_id && "btn-primary",
            !@selected_view_id && "btn-ghost border border-neutral"
          ]}
        >
          <.icon name="hero-bookmark" class="size-4" />
          <span class={["max-w-32 truncate", @compact && "hidden md:inline"]}>
            {@button_title}
          </span>
          <.icon name="hero-chevron-down" class={@chevron_class} />
        </div>
        <ul
          tabindex="0"
          class="dropdown-content z-50 menu p-2 shadow-lg bg-base-100 rounded-box w-64 border border-neutral mt-1"
        >
          <%!-- Saved Views List --%>
          <li :if={@saved_views == []} class="menu-title">
            <span class="text-base-content/50">No saved views</span>
          </li>
          <li :for={view <- @saved_views}>
            <div class="flex items-center justify-between w-full gap-1 px-0">
              <button
                type="button"
                phx-click="load_saved_view"
                phx-value-id={view.id}
                class={[
                  "flex-1 truncate text-left px-3 py-2 rounded-lg hover:bg-base-200",
                  @selected_view_id == view.id && "bg-primary/10 text-primary font-medium"
                ]}
              >
                {view.name}
              </button>
              <span :if={view.is_default} class="badge badge-xs badge-primary shrink-0">
                Default
              </span>
              <button
                type="button"
                phx-click="delete_saved_view"
                phx-value-id={view.id}
                class="btn btn-ghost btn-xs opacity-50 hover:opacity-100 shrink-0"
              >
                <.icon name="hero-trash" class="size-3" />
              </button>
            </div>
          </li>

          <%!-- Divider --%>
          <li :if={@saved_views != []} class="h-px bg-neutral my-1"></li>

          <%!-- Actions --%>
          <li>
            <button type="button" phx-click="open_save_view_modal" class="flex items-center gap-2">
              <.icon name="hero-plus" class="size-4" />
              Save Current View
            </button>
          </li>
          <li :if={@selected_view_id}>
            <button type="button" phx-click="clear_saved_view" class="flex items-center gap-2">
              <.icon name="hero-x-mark" class="size-4" />
              Clear Selection
            </button>
          </li>
        </ul>
      </div>

      <%!-- Save Modal --%>
      <.save_view_modal
        :if={@show_save_modal}
        form={@save_form}
      />
    </div>
    """
  end

  @doc """
  Modal for saving the current view.
  """
  attr(:form, :any, default: nil)

  def save_view_modal(assigns) do
    ~H"""
    <div class="modal modal-open" phx-window-keydown="close_save_view_modal" phx-key="escape">
      <div class="modal-box max-w-md">
        <h3 class="font-bold text-lg mb-4">Save Current View</h3>
        <form phx-submit="save_current_view" class="space-y-4">
          <div class="form-control">
            <label class="label">
              <span class="label-text">View Name</span>
            </label>
            <input
              type="text"
              name="name"
              placeholder="e.g., Open Invoices Q4"
              required
              maxlength="100"
              class="input input-bordered w-full"
              autofocus
            />
          </div>
          <div class="form-control">
            <label class="label">
              <span class="label-text">Description (optional)</span>
            </label>
            <textarea
              name="description"
              placeholder="What does this view filter for?"
              maxlength="500"
              rows="2"
              class="textarea textarea-bordered w-full"
            ></textarea>
          </div>
          <div class="form-control">
            <label class="label cursor-pointer justify-start gap-2">
              <input type="checkbox" name="is_default" value="true" class="checkbox checkbox-sm" />
              <span class="label-text">Set as default view</span>
            </label>
          </div>
          <div class="modal-action">
            <button type="button" phx-click="close_save_view_modal" class="btn btn-ghost">
              Cancel
            </button>
            <button type="submit" class="btn btn-primary">
              Save View
            </button>
          </div>
        </form>
      </div>
      <div class="modal-backdrop bg-black/30" phx-click="close_save_view_modal"></div>
    </div>
    """
  end

  # Helper to get the selected view name
  defp selected_view_name(_views, nil), do: nil

  defp selected_view_name(views, id) do
    case Enum.find(views, &(&1.id == id)) do
      nil -> nil
      view -> view.name
    end
  end
end
