# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ListPage.GroupingSortPopover do
  @moduledoc """
  Popover for grouping and sorting controls.

  Provides a dropdown popover with group by and sort by options.

  ## Usage

      <GroupingSortPopover.grouping_sort_popover
        group_by={@group_by}
        group_options={[
          {"None", ""},
          {"Customer", "customer"},
          {"Status", "status"}
        ]}
        sort_field={@sort_field}
        sort_dir={@sort_dir}
        sort_options={[
          {"Date", "date"},
          {"Amount", "amount"}
        ]}
      />
  """
  use Phoenix.Component

  import BackfillWeb.CoreComponents, only: [icon: 1]

  # ============================================================================
  # Grouping Sort Popover Component
  # ============================================================================

  @doc """
  Renders a popover with grouping and sorting controls.
  """
  attr(:id, :string, default: "grouping-sort-popover", doc: "Unique ID for the popover")
  attr(:group_by, :string, default: nil, doc: "Current group by field")
  attr(:group_options, :list, required: true, doc: "List of {label, value} tuples for grouping")
  attr(:sort_field, :string, default: nil, doc: "Current sort field")
  attr(:sort_dir, :atom, default: :asc, doc: "Sort direction - :asc or :desc")
  attr(:sort_options, :list, required: true, doc: "List of {label, value} tuples for sorting")
  attr(:apply_event, :string, default: "apply_grouping_sort", doc: "Event for apply button")
  attr(:clear_event, :string, default: "clear_grouping_sort", doc: "Event for clear button")

  def grouping_sort_popover(assigns) do
    # Compute display label for button
    display_parts = []

    display_parts =
      if assigns.group_by && assigns.group_by != "" do
        group_label =
          Enum.find_value(assigns.group_options, "Group", fn {label, val} ->
            if val == assigns.group_by, do: label
          end)

        display_parts ++ ["Grouped by #{group_label}"]
      else
        display_parts
      end

    display_parts =
      if assigns.sort_field do
        sort_label =
          Enum.find_value(assigns.sort_options, "Sort", fn {label, val} ->
            if val == assigns.sort_field, do: label
          end)

        dir = if assigns.sort_dir == :desc, do: "↓", else: "↑"
        display_parts ++ ["#{sort_label} #{dir}"]
      else
        display_parts
      end

    display_text =
      if display_parts == [] do
        "Group & Sort"
      else
        Enum.join(display_parts, ", ")
      end

    has_settings = assigns.group_by not in [nil, ""] or assigns.sort_field != nil

    assigns =
      assigns
      |> assign(:display_text, display_text)
      |> assign(:has_settings, has_settings)

    ~H"""
    <div class="dropdown dropdown-end" id={@id}>
      <label
        tabindex="0"
        class={[
          "btn btn-sm gap-2",
          @has_settings && "btn-primary btn-outline",
          !@has_settings && "btn-ghost"
        ]}
      >
        <.icon name="hero-adjustments-horizontal" class="size-4" />
        <span class="max-w-[200px] truncate">{@display_text}</span>
        <.icon name="hero-chevron-down" class="size-3" />
      </label>
      <div tabindex="0" class="dropdown-content mt-2 p-4 shadow-lg bg-base-100 rounded-box w-72 z-20 border border-neutral">
        <form phx-submit={@apply_event}>
          <%!-- Group By Section --%>
          <div class="mb-4">
            <label class="block text-xs font-semibold text-base-content/70 uppercase tracking-wider mb-2">
              Group by
            </label>
            <div class="space-y-1">
              <%= for {label, value} <- @group_options do %>
                <label class="flex items-center gap-2 px-2 py-1.5 rounded hover:bg-base-200 cursor-pointer">
                  <input
                    type="radio"
                    name="group_by"
                    value={value}
                    checked={(@group_by || "") == value}
                    class="radio radio-sm radio-primary"
                  />
                  <span class="text-sm">{label}</span>
                </label>
              <% end %>
            </div>
          </div>

          <div class="divider my-2"></div>

          <%!-- Sort By Section --%>
          <div class="mb-4">
            <label class="block text-xs font-semibold text-base-content/70 uppercase tracking-wider mb-2">
              Sort by
            </label>
            <div class="space-y-1">
              <%= for {label, value} <- @sort_options do %>
                <label class="flex items-center gap-2 px-2 py-1.5 rounded hover:bg-base-200 cursor-pointer">
                  <input
                    type="radio"
                    name="sort_field"
                    value={value}
                    checked={@sort_field == value}
                    class="radio radio-sm radio-primary"
                  />
                  <span class="text-sm">{label}</span>
                </label>
              <% end %>
            </div>
          </div>

          <%!-- Sort Direction --%>
          <div class="mb-4">
            <div class="flex gap-4">
              <label class="flex items-center gap-2 cursor-pointer">
                <input
                  type="radio"
                  name="sort_dir"
                  value="asc"
                  checked={@sort_dir == :asc}
                  class="radio radio-sm radio-primary"
                />
                <span class="text-sm">Ascending</span>
              </label>
              <label class="flex items-center gap-2 cursor-pointer">
                <input
                  type="radio"
                  name="sort_dir"
                  value="desc"
                  checked={@sort_dir == :desc}
                  class="radio radio-sm radio-primary"
                />
                <span class="text-sm">Descending</span>
              </label>
            </div>
          </div>

          <div class="divider my-2"></div>

          <%!-- Actions --%>
          <div class="flex justify-end gap-2">
            <button
              type="button"
              phx-click={@clear_event}
              class="btn btn-ghost btn-sm"
            >
              Clear
            </button>
            <button type="submit" class="btn btn-primary btn-sm">
              Apply
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Compact Variant
  # ============================================================================

  @doc """
  A more compact button-based variant for the header toolbar.
  """
  attr(:group_by, :string, default: nil)
  attr(:group_options, :list, required: true)
  attr(:sort_field, :string, default: nil)
  attr(:sort_dir, :atom, default: :asc)
  attr(:sort_options, :list, required: true)
  attr(:group_event, :string, default: "change_group", doc: "Event for group change")
  attr(:sort_event, :string, default: "change_sort", doc: "Event for sort change")

  def grouping_sort_buttons(assigns) do
    ~H"""
    <div class="flex items-center gap-2">
      <%!-- Group By Dropdown --%>
      <div class="dropdown dropdown-end">
        <label tabindex="0" class="btn btn-ghost btn-sm gap-1">
          <.icon name="hero-squares-2x2" class="size-4" />
          <%= if @group_by && @group_by != "" do %>
            <span class="text-primary">
              {get_option_label(@group_options, @group_by)}
            </span>
          <% else %>
            <span class="text-base-content/60">Group</span>
          <% end %>
          <.icon name="hero-chevron-down" class="size-3" />
        </label>
        <ul tabindex="0" class="dropdown-content menu p-2 shadow-lg bg-base-100 rounded-box w-48 z-20 border border-neutral">
          <%= for {label, value} <- @group_options do %>
            <li>
              <button
                type="button"
                phx-click={@group_event}
                phx-value-field={value}
                class={@group_by == value && "active"}
              >
                {label}
              </button>
            </li>
          <% end %>
        </ul>
      </div>

      <%!-- Sort By Dropdown --%>
      <div class="dropdown dropdown-end">
        <label tabindex="0" class="btn btn-ghost btn-sm gap-1">
          <.icon name="hero-arrows-up-down" class="size-4" />
          <%= if @sort_field do %>
            <span class="text-primary">
              {get_option_label(@sort_options, @sort_field)}
            </span>
            <.icon
              name={if @sort_dir == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
              class="size-3 text-primary"
            />
          <% else %>
            <span class="text-base-content/60">Sort</span>
            <.icon name="hero-chevron-down" class="size-3" />
          <% end %>
        </label>
        <ul tabindex="0" class="dropdown-content menu p-2 shadow-lg bg-base-100 rounded-box w-48 z-20 border border-neutral">
          <%= for {label, value} <- @sort_options do %>
            <li>
              <button
                type="button"
                phx-click={@sort_event}
                phx-value-field={value}
                class={@sort_field == value && "active"}
              >
                <span class="flex-1">{label}</span>
                <%= if @sort_field == value do %>
                  <.icon
                    name={if @sort_dir == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
                    class="size-4"
                  />
                <% end %>
              </button>
            </li>
          <% end %>
        </ul>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp get_option_label(options, value) do
    Enum.find_value(options, value, fn {label, val} ->
      if val == value, do: label
    end)
  end
end
