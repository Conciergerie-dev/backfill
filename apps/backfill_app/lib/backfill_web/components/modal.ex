# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.Modal do
  @moduledoc """
  A reusable modal dialog component.

  ## Usage

      <.modal
        title="Confirm Action"
        subtitle="This action cannot be undone"
        on_close="close_modal"
      >
        <p>Are you sure you want to proceed?</p>

        <:footer>
          <.button variant="ghost" phx-click="close_modal">Cancel</.button>
          <.button variant="primary" phx-click="confirm">Confirm</.button>
        </:footer>
      </.modal>
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  attr(:title, :string, required: true, doc: "Modal title")
  attr(:subtitle, :string, default: nil, doc: "Optional subtitle below the title")
  attr(:on_close, :string, required: true, doc: "Event name to trigger when closing the modal")

  attr(:size, :string,
    default: "md",
    values: ["sm", "md", "lg", "xl", "full"],
    doc: "Modal width"
  )

  attr(:id, :string, default: "modal", doc: "Modal ID for accessibility")
  attr(:show_close_button, :boolean, default: true, doc: "Show the X close button")

  attr(:phx_target, :any,
    default: nil,
    doc: "Optional phx-target for close events (e.g. @myself)"
  )

  slot(:inner_block, required: true, doc: "Modal body content")
  slot(:footer, doc: "Footer content (typically action buttons)")

  def modal(assigns) do
    ~H"""
    <div
      id={@id}
      class="fixed inset-0 z-50 flex items-center justify-center p-4"
      aria-labelledby={"#{@id}-title"}
      role="dialog"
      aria-modal="true"
      phx-window-keydown={@on_close}
      phx-key="Escape"
      phx-target={@phx_target}
    >
      <!-- Background overlay -->
      <div
        class="absolute inset-0 bg-base-300/50"
        phx-click={@on_close}
        phx-target={@phx_target}
        aria-hidden="true"
      />

      <!-- Modal panel -->
      <div class={["relative bg-base-100 rounded-lg shadow-xl w-full", modal_size_class(@size)]}>
        <!-- Header -->
        <div class="px-6 py-4 border-b border-neutral/50">
          <div class="flex items-start justify-between">
            <div>
              <h2 class="text-lg font-semibold text-base-content" id={"#{@id}-title"}>
                {@title}
              </h2>
              <%= if @subtitle do %>
                <p class="text-sm text-base-content/60 mt-1">{@subtitle}</p>
              <% end %>
            </div>
            <%= if @show_close_button do %>
              <button
                phx-click={@on_close}
                phx-target={@phx_target}
                class="btn btn-sm btn-ghost btn-circle -mr-2 -mt-1"
                aria-label="Close"
              >
                <.icon name="hero-x-mark" class="size-5" />
              </button>
            <% end %>
          </div>
        </div>

        <!-- Body -->
        <div class="px-6 py-4">
          {render_slot(@inner_block)}
        </div>

        <!-- Footer -->
        <%= if @footer != [] do %>
          <div class="px-6 py-4 border-t border-neutral/50 flex justify-end gap-3">
            <%= for footer <- @footer do %>
              {render_slot(footer)}
            <% end %>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr(:title, :string, required: true, doc: "Dialog title")
  attr(:subtitle, :string, default: nil, doc: "Optional subtitle")
  attr(:on_cancel, :string, required: true, doc: "Event for cancel/close")
  attr(:on_confirm, :string, required: true, doc: "Event for confirm action")
  attr(:confirm_label, :string, default: "Confirm", doc: "Confirm button text")
  attr(:cancel_label, :string, default: "Cancel", doc: "Cancel button text")
  attr(:dangerous, :boolean, default: false, doc: "Use error styling for confirm button")
  attr(:id, :string, default: "confirm-dialog", doc: "Dialog ID")
  attr(:size, :string, default: "sm", doc: "Modal width")
  attr(:phx_target, :any, default: nil, doc: "Optional phx-target for events")
  attr(:confirm_values, :map, default: %{}, doc: "phx-value-* attrs splatted on confirm button")
  attr(:confirm_id, :string, default: nil, doc: "Optional HTML id for the confirm button")

  slot(:inner_block, required: true, doc: "Rich message content")

  def confirm_dialog(assigns) do
    ~H"""
    <.modal
      title={@title}
      subtitle={@subtitle}
      on_close={@on_cancel}
      size={@size}
      id={@id}
      phx_target={@phx_target}
    >
      {render_slot(@inner_block)}
      <:footer>
        <button
          type="button"
          phx-click={@on_cancel}
          phx-target={@phx_target}
          class="btn btn-ghost btn-sm"
        >
          {@cancel_label}
        </button>
        <button
          type="button"
          id={@confirm_id}
          phx-click={@on_confirm}
          phx-target={@phx_target}
          class={["btn btn-sm", if(@dangerous, do: "btn-error", else: "btn-primary")]}
          {@confirm_values}
        >
          {@confirm_label}
        </button>
      </:footer>
    </.modal>
    """
  end

  defp modal_size_class("sm"), do: "max-w-sm"
  defp modal_size_class("md"), do: "max-w-md"
  defp modal_size_class("lg"), do: "max-w-lg"
  defp modal_size_class("xl"), do: "max-w-xl"
  defp modal_size_class("full"), do: "max-w-4xl"
  defp modal_size_class(_), do: "max-w-md"
end
