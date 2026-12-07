# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.SlideOutPanel do
  @moduledoc """
  A reusable slide-out panel component that slides in from the right side of the screen.

  ## Usage

      <.slide_out_panel
        title="Edit Item"
        subtitle="Optional subtitle"
        on_close="close_panel"
      >
        <:header_extra>
          <!-- Optional extra header content -->
        </:header_extra>

        <!-- Panel body content -->
        <form phx-submit="save">
          ...
        </form>

        <:footer>
          <.button variant="ghost" phx-click="close_panel">Cancel</.button>
          <.button variant="primary" type="submit">Save</.button>
        </:footer>
      </.slide_out_panel>
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  attr(:title, :string, required: true, doc: "Panel title")
  attr(:subtitle, :string, default: nil, doc: "Optional subtitle below the title")
  attr(:on_close, :string, required: true, doc: "Event name to trigger when closing the panel")
  attr(:size, :string, default: "md", values: ["sm", "md", "lg", "xl"], doc: "Panel width")
  attr(:z_index, :string, default: "70", doc: "z-index value for stacking panels")
  attr(:id, :string, default: "slide-out-panel", doc: "Panel ID for accessibility")
  attr(:phx_target, :any, default: nil, doc: "Optional LiveView or LiveComponent event target")

  slot(:header_extra, doc: "Optional extra content in the header area")
  slot(:inner_block, required: true, doc: "Panel body content")
  slot(:footer, doc: "Footer content (typically action buttons)")

  def slide_out_panel(assigns) do
    ~H"""
    <div
      id={@id}
      class="fixed inset-0 overflow-hidden"
      style={"z-index: #{@z_index}"}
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

      <!-- Slide-out panel -->
      <div class="fixed inset-0 sm:inset-y-0 sm:left-auto sm:right-0 flex sm:pl-10 sm:max-w-full">
        <div class={["w-full sm:w-screen", panel_size_class(@size)]}>
          <div class="flex h-full flex-col bg-base-100 shadow-xl">
            <!-- Header -->
            <div class="flex items-center justify-between px-4 py-3 sm:px-6 sm:py-4 border-b border-neutral/50">
              <div>
                <h2 class="text-lg font-semibold text-base-content" id={"#{@id}-title"}>
                  {@title}
                </h2>
                <%= if @subtitle do %>
                  <p class="text-sm text-base-content/60 mt-0.5">{@subtitle}</p>
                <% end %>
              </div>
              <button phx-click={@on_close} phx-target={@phx_target} class="btn btn-sm btn-ghost btn-circle" aria-label="Close">
                <.icon name="hero-x-mark" class="size-5" />
              </button>
            </div>

            <!-- Header extra slot -->
            <%= for header_extra <- @header_extra do %>
              {render_slot(header_extra)}
            <% end %>

            <!-- Body -->
            <div class="flex-1 overflow-y-auto relative">
              {render_slot(@inner_block)}
            </div>

            <!-- Footer -->
            <%= if @footer != [] do %>
              <div class="px-4 py-3 sm:px-6 sm:py-4 bg-base-100 border-t border-neutral/50">
                <div class="flex items-center justify-end gap-3">
                  <%= for footer <- @footer do %>
                    {render_slot(footer)}
                  <% end %>
                </div>
              </div>
            <% end %>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp panel_size_class("sm"), do: "max-w-none sm:max-w-sm"
  defp panel_size_class("md"), do: "max-w-none sm:max-w-md"
  defp panel_size_class("lg"), do: "max-w-none sm:max-w-lg"
  defp panel_size_class("xl"), do: "max-w-none sm:max-w-xl"
  defp panel_size_class(_), do: "max-w-none sm:max-w-md"
end
