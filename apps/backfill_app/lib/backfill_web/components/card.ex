# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.Card do
  @moduledoc """
  Card component for panel wrappers with optional header and footer.
  """
  use Phoenix.Component

  @doc """
  Renders a card panel with optional header and footer sections.

  ## Examples

      <.card>
        <p>Card content</p>
      </.card>

      <.card>
        <:header>
          <h2>Card Title</h2>
        </:header>
        <p>Card content</p>
      </.card>

      <.card variant="highlighted">
        <:header>
          <h2>Featured Card</h2>
          <:actions>
            <button>Action</button>
          </:actions>
        </:header>
        <p>Card content</p>
        <:footer>
          Footer content
        </:footer>
      </.card>
  """
  attr(:variant, :string,
    values: ~w(default highlighted empty),
    default: "default",
    doc: "the card style variant"
  )

  attr(:class, :string, default: nil, doc: "additional CSS classes")
  attr(:inner_block_class, :string, default: "p-6", doc: "additional CSS classes for inner_block")
  attr(:rest, :global, doc: "arbitrary HTML attributes")

  slot :header, doc: "optional card header" do
    slot(:actions, doc: "header action buttons")
  end

  slot(:inner_block, required: true, doc: "the card content")
  slot(:footer, doc: "optional card footer")

  def card(assigns) do
    ~H"""
    <div
      class={[
        "rounded-xl border shadow-sm",
        variant_class(@variant),
        @class
      ]}
      {@rest}
    >
      <div
        :if={@header != []}
        class="border-b border-neutral/50 px-6 py-3 flex items-center justify-between"
      >
        <div class="flex-1">
          {render_slot(@header)}
        </div>
        <div :if={header_has_actions?(@header)} class="flex items-center gap-2">
          <%= for header <- @header, action <- header[:actions] || [] do %>
            {render_slot(action)}
          <% end %>
        </div>
      </div>

      <div class={@inner_block_class}>
        {render_slot(@inner_block)}
      </div>

      <div :if={@footer != []} class="border-t border-neutral/50 px-6 py-3 bg-base-200 rounded-b-xl">
        {render_slot(@footer)}
      </div>
    </div>
    """
  end

  defp variant_class("default"), do: "border-neutral/50 bg-base-100"
  defp variant_class("highlighted"), do: "border-primary/30 bg-primary/5"
  defp variant_class("empty"), do: "border-dashed border-neutral/50 bg-base-200/50"

  defp header_has_actions?(header) do
    Enum.any?(header, fn h -> h[:actions] != nil && h[:actions] != [] end)
  end
end
