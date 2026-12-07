# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.LineItemsEditor do
  @moduledoc """
  Legacy row-table line editor plus line-item parsing helpers.

  New editable transaction forms should render `LineItemsGrid`. This module
  remains for parsing, decimal, amount, and empty-line helpers until those
  utilities are split out of the old component module.

  ## Events Emitted

  - `add_line` - Add new line item
  - `remove_line` with `%{"index" => idx}` - Remove line at index
  - `reorder_lines` with `%{"from" => f, "to" => t}` - Reorder lines

  ## Messages Sent (via SearchableSelect LiveComponent)

  - `{"item_selected", %{id: item_id, transaction_id: line_index}}` - When item selected
  """
  use Phoenix.Component

  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Helpers.Formatting

  attr(:line_items, :list, required: true, doc: "List of line item maps")
  attr(:items, :list, default: [], doc: "Items for dropdown (products/services)")
  attr(:currency, :string, default: "USD", doc: "Currency for formatting")
  attr(:show_item_dropdown, :boolean, default: true, doc: "Show product/service selector")
  attr(:show_quantity, :boolean, default: true, doc: "Show quantity field")

  attr(:show_account, :boolean,
    default: false,
    doc: "Show account selector per line"
  )

  attr(:accounts, :list, default: [], doc: "Accounts for dropdown")

  attr(:account_label, :string,
    default: "Account",
    doc: "Column header label for account dropdown"
  )

  attr(:account_field, :string,
    default: "account_id",
    doc: "Form field name for account per line"
  )

  attr(:show_class, :boolean, default: false, doc: "Show class dimension per line")
  attr(:show_location, :boolean, default: false, doc: "Show location dimension per line")
  attr(:classes, :list, default: [], doc: "Class dimension options")
  attr(:locations, :list, default: [], doc: "Location dimension options")

  attr(:min_items, :integer, default: 1, doc: "Minimum items to keep")
  attr(:read_only, :boolean, default: false, doc: "Disable editing")
  attr(:field_prefix, :string, default: "lines", doc: "Form field prefix for line items")
  attr(:add_item_label, :string, default: nil, doc: "Label for 'Add New' item option")
  attr(:add_item_event, :string, default: nil, doc: "Event to trigger when 'Add New' is clicked")
  attr(:show_total_summary, :boolean, default: true, doc: "Show footer total summary")

  attr(:show_tax, :boolean, default: false, doc: "Show per-line tax fields as a sub-row")

  attr(:tax_statuses, :list,
    default: [
      {"taxable", "Taxable"},
      {"exempt", "Exempt"},
      {"zero_rated", "Zero-rated"},
      {"reverse_charge", "Reverse charge"},
      {"not_applicable", "N/A"}
    ],
    doc: "Tax status options shown when show_tax is true"
  )

  def line_items_editor(assigns) do
    ~H"""
    <div class="bg-base-100 rounded-lg border border-neutral p-4">
      <div class="flex items-center justify-between mb-4">
        <h2 class="text-sm font-semibold text-base-content">Line Items</h2>
        <%= unless @read_only do %>
          <button
            type="button"
            phx-click="add_line"
            class="inline-flex items-center gap-1 text-xs text-primary hover:text-primary/80"
          >
            <span class="hero-plus size-3.5" />
            Add Line
          </button>
        <% end %>
      </div>

      <%!-- Header Row (desktop only) --%>
      <div class="hidden lg:flex items-end gap-2 mb-1">
        <div class="w-5 flex-shrink-0"></div>
        <div class={["flex-1 min-w-0 grid gap-2", grid_class(assigns)]}>
          <%= if @show_item_dropdown do %>
            <div class="col-span-2">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                Product/Service
              </label>
            </div>
          <% end %>
          <%= if @show_account do %>
            <div class="col-span-3">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                {@account_label}
              </label>
            </div>
          <% end %>
          <div class={desc_span(assigns)}>
            <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
              Description
            </label>
          </div>
          <%= if @show_quantity do %>
            <div class="col-span-1">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                Qty
              </label>
            </div>
            <div class="col-span-2">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                Rate
              </label>
            </div>
          <% end %>
          <%= if @show_class do %>
            <div class="col-span-2">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                Class
              </label>
            </div>
          <% end %>
          <%= if @show_location do %>
            <div class="col-span-2">
              <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
                Location
              </label>
            </div>
          <% end %>
          <div class="col-span-2">
            <label class="block text-[11px] font-medium text-base-content/60 uppercase tracking-wide">
              Amount
            </label>
          </div>
        </div>
        <div class="w-6 flex-shrink-0"></div>
      </div>

      <%!-- Line Items List (Sortable) --%>
      <div id="line-items-container" phx-hook="Sortable" class="space-y-0">
        <%= for {line, idx} <- Enum.with_index(@line_items) do %>
          <div
              id={"line-#{idx}"}
              data-sortable-item
              draggable={to_string(not @read_only)}
              class={[
                "bg-base-100 border-b border-neutral/20 transition",
                if(not @read_only, do: "cursor-move hover:bg-base-200/30")
              ]}
            >
              <div class="flex lg:items-center gap-2 py-3 lg:py-1">
              <%!-- Drag Handle --%>
              <div class="w-5 flex-shrink-0 flex justify-center lg:mt-0 mt-1">
                <%= if @read_only do %>
                  <span class="w-3" />
                <% else %>
                  <span class="hero-bars-3 size-3 text-base-content/40" />
                <% end %>
              </div>

              <%!-- Data Fields Grid --%>
              <div class={["flex-1 min-w-0 grid gap-2 items-center grid-cols-1", lg_grid_class(assigns)]}>
                <%!-- Product/Service Dropdown --%>
                <%= if @show_item_dropdown do %>
                  <div class="lg:col-span-2">
                    <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Product/Service</label>
                    <.live_component
                      module={SearchableSelect}
                      id={"line-item-select-#{idx}"}
                      name={"#{@field_prefix}[#{idx}][item_id]"}
                      value={line["item_id"]}
                      options={Enum.map(@items, fn item ->
                        %{id: item.id, name: item.name, secondary: item.sku}
                      end)}
                      placeholder="Select item..."
                      disabled={@read_only}
                      on_select="item_selected"
                      transaction_id={to_string(idx)}
                      add_new_label={@add_item_label}
                      add_new_event={@add_item_event}
                      class="text-sm"
                      input_class="input-sm"
                    />
                  </div>
                <% end %>

                <%!-- Account Dropdown --%>
                <%= if @show_account do %>
                  <div class="lg:col-span-3">
                    <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">{@account_label}</label>
                    <.live_component
                      module={SearchableSelect}
                      id={"line-account-#{idx}"}
                      name={"#{@field_prefix}[#{idx}][#{@account_field}]"}
                      value={line[@account_field]}
                      options={@accounts}
                      placeholder="Select account..."
                      disabled={@read_only}
                      on_select="line_account_selected"
                      transaction_id={to_string(idx)}
                      class="text-sm"
                      input_class="input-sm"
                    />
                  </div>
                <% end %>

                <%!-- Description --%>
                <div class={desc_span(assigns)}>
                  <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Description</label>
                  <input
                    type="text"
                    name={"#{@field_prefix}[#{idx}][description]"}
                    value={line["description"]}
                    placeholder="Description"
                    disabled={@read_only}
                    class="w-full px-1.5 py-1 text-[13px] border border-neutral rounded-lg bg-base-100 focus:border-primary focus:ring-2 focus:ring-primary focus:outline-none disabled:opacity-50"
                  />
                </div>

                <%!-- Quantity + Rate (side by side on mobile) --%>
                <%= if @show_quantity do %>
                  <div class="grid grid-cols-2 gap-2 lg:contents">
                    <div class="lg:col-span-1">
                      <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Qty</label>
                      <input
                        type="number"
                        name={"#{@field_prefix}[#{idx}][quantity]"}
                        value={line["quantity"]}
                        step="any"
                        min="0"
                        placeholder="1"
                        disabled={@read_only}
                        class="w-full px-1.5 py-1 text-[13px] border border-neutral rounded-lg bg-base-100 focus:border-primary focus:ring-2 focus:ring-primary focus:outline-none disabled:opacity-50"
                      />
                    </div>
                    <div class="lg:col-span-2">
                      <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Rate</label>
                      <input
                        type="number"
                        name={"#{@field_prefix}[#{idx}][rate]"}
                        value={line["rate"]}
                        step="0.01"
                        min="0"
                        placeholder="0.00"
                        disabled={@read_only}
                        class="w-full px-1.5 py-1 text-[13px] border border-neutral rounded-lg bg-base-100 focus:border-primary focus:ring-2 focus:ring-primary focus:outline-none disabled:opacity-50"
                      />
                    </div>
                  </div>
                <% end %>

                <%!-- Class Dimension --%>
                <%= if @show_class do %>
                  <div class="lg:col-span-2">
                    <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Class</label>
                    <.live_component
                      module={SearchableSelect}
                      id={"line-class-#{idx}"}
                      name={"#{@field_prefix}[#{idx}][dimension_class]"}
                      value={get_in(line, ["dimensions", "class"])}
                      options={Enum.map(@classes, &%{id: &1.name, name: &1.name})}
                      placeholder="Class..."
                      disabled={@read_only}
                      on_select="line_class_selected"
                      transaction_id={to_string(idx)}
                      class="text-sm"
                      input_class="input-sm"
                    />
                  </div>
                <% end %>

                <%!-- Location Dimension --%>
                <%= if @show_location do %>
                  <div class="lg:col-span-2">
                    <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Location</label>
                    <.live_component
                      module={SearchableSelect}
                      id={"line-location-#{idx}"}
                      name={"#{@field_prefix}[#{idx}][dimension_location]"}
                      value={get_in(line, ["dimensions", "location"])}
                      options={Enum.map(@locations, &%{id: &1.name, name: &1.name})}
                      placeholder="Location..."
                      disabled={@read_only}
                      on_select="line_location_selected"
                      transaction_id={to_string(idx)}
                      class="text-sm"
                      input_class="input-sm"
                    />
                  </div>
                <% end %>

                <%!-- Amount --%>
                <div class="lg:col-span-2">
                  <label class="lg:hidden block text-[11px] font-medium text-base-content/60 uppercase tracking-wide mb-0.5">Amount</label>
                  <input
                    type="number"
                    name={"#{@field_prefix}[#{idx}][amount]"}
                    value={line["amount"]}
                    step="0.01"
                    min="0"
                    placeholder="0.00"
                    disabled={@read_only}
                    class="w-full px-1.5 py-1 text-[13px] border border-neutral rounded-lg bg-base-100 focus:border-primary focus:ring-2 focus:ring-primary focus:outline-none disabled:opacity-50"
                  />
                </div>
              </div>

              <%!-- Delete Button --%>
              <div class="w-6 flex-shrink-0 flex justify-center">
                <%= if not @read_only and length(@line_items) > @min_items do %>
                  <button
                    type="button"
                    phx-click="remove_line"
                    phx-value-index={idx}
                    class="p-1 text-error/60 hover:text-error hover:bg-error/10 rounded transition"
                    title="Delete line"
                  >
                    <span class="hero-trash size-3.5" />
                  </button>
                <% else %>
                  <div class="w-6" />
                <% end %>
              </div>
              </div>

              <%= if @show_tax do %>
                <div class="flex flex-wrap items-center gap-x-3 gap-y-1 pl-7 pr-8 pb-2 text-[11px] text-base-content/70">
                  <div class="flex items-center gap-1">
                    <label class="font-medium uppercase tracking-wide">Tax Code</label>
                    <input
                      type="text"
                      name={"#{@field_prefix}[#{idx}][tax_code]"}
                      value={line["tax_code"] || ""}
                      disabled={@read_only}
                      class="px-1.5 py-0.5 text-[12px] border border-neutral rounded bg-base-100 focus:border-primary focus:outline-none disabled:opacity-50"
                    />
                  </div>
                  <div class="flex items-center gap-1">
                    <label class="font-medium uppercase tracking-wide">Tax Rate</label>
                    <input
                      type="number"
                      name={"#{@field_prefix}[#{idx}][tax_rate]"}
                      value={line["tax_rate"]}
                      step="0.0001"
                      min="0"
                      placeholder="0"
                      disabled={@read_only}
                      class="w-20 px-1.5 py-0.5 text-[12px] border border-neutral rounded bg-base-100 focus:border-primary focus:outline-none disabled:opacity-50"
                    />
                  </div>
                  <div class="flex items-center gap-1">
                    <label class="font-medium uppercase tracking-wide">Tax Amount</label>
                    <input
                      type="text"
                      readonly
                      value={line["tax_amount"] || ""}
                      placeholder="0.00"
                      class="w-24 px-1.5 py-0.5 text-[12px] border border-neutral rounded bg-base-200/40 text-right text-base-content/70"
                    />
                    <input
                      type="hidden"
                      name={"#{@field_prefix}[#{idx}][tax_amount]"}
                      value={line["tax_amount"]}
                    />
                  </div>
                  <div class="flex items-center gap-1">
                    <label class="font-medium uppercase tracking-wide">Status</label>
                    <select
                      name={"#{@field_prefix}[#{idx}][tax_status]"}
                      disabled={@read_only}
                      class="px-1.5 py-0.5 text-[12px] border border-neutral rounded bg-base-100 focus:border-primary focus:outline-none disabled:opacity-50"
                    >
                      <%= for {value, label} <- @tax_statuses do %>
                        <option value={value} selected={(line["tax_status"] || "taxable") == value}>
                          {label}
                        </option>
                      <% end %>
                    </select>
                  </div>
                </div>
              <% end %>
            </div>
        <% end %>
      </div>

      <%!-- Total --%>
      <div :if={@show_total_summary} class="mt-3 pt-3 border-t border-neutral flex justify-end">
        <div class="text-right">
          <span class="text-xs text-base-content/60">Total Amount</span>
          <p class="text-lg font-semibold text-base-content">
            <%= Formatting.format_currency(calculate_total(@line_items), @currency) %>
          </p>
        </div>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Helper Functions
  # ============================================================================

  @doc "Moves an existing form line, keeping its identity and unsaved values."
  def reorder(lines, from, to)
      when is_integer(from) and is_integer(to) and from >= 0 and to >= 0 and
             from < length(lines) and to < length(lines) do
    {line, remaining} = List.pop_at(lines, from)
    List.insert_at(remaining, to, line)
  end

  def reorder(lines, _from, _to), do: lines

  @doc """
  Creates an empty line item map with default values.
  """
  def initial_line_item(_index \\ 0) do
    %{
      "item_id" => nil,
      "description" => "",
      "quantity" => "1",
      "rate" => "",
      "amount" => "",
      "dimensions" => %{}
    }
  end

  @doc """
  Creates an empty expense line item map with default values.
  """
  def initial_expense_line_item(amount \\ "") do
    %{
      "id" => Ash.UUID.generate(),
      "line_number" => 1,
      "description" => "",
      "amount" => amount,
      "expense_account_id" => nil,
      "expense_account_code" => nil
    }
  end

  @doc """
  Parses form params into a list of line item maps.
  Preserves empty lines so rows don't disappear while editing.
  """
  def parse_lines(nil), do: [initial_line_item(0)]

  def parse_lines(lines_map) when is_map(lines_map) do
    lines_map
    |> Enum.sort_by(fn {k, _v} -> String.to_integer(k) end)
    |> Enum.map(fn {_k, v} -> normalize_line_dimensions(v) end)
    |> case do
      [] -> [initial_line_item(0)]
      lines -> lines
    end
  end

  defp normalize_line_dimensions(line) when is_map(line) do
    # Extract flat dimension_class / dimension_location into nested "dimensions" map
    dims = line["dimensions"] || %{}

    dims =
      dims
      |> maybe_put_dim("class", line["dimension_class"])
      |> maybe_put_dim("location", line["dimension_location"])

    line
    |> Map.put("dimensions", dims)
    |> Map.drop(["dimension_class", "dimension_location"])
  end

  defp maybe_put_dim(dims, _key, nil), do: dims
  defp maybe_put_dim(dims, _key, ""), do: dims
  defp maybe_put_dim(dims, key, value), do: Map.put(dims, key, value)

  @doc """
  Strips completely empty lines. Use at save time to clean up before persisting.
  """
  def strip_empty_lines(lines) do
    lines
    |> Enum.reject(&line_blank?/1)
    |> case do
      [] -> [initial_line_item(0)]
      kept -> kept
    end
  end

  @doc """
  Like `strip_empty_lines/1` but for expense line items.
  """
  def strip_empty_expense_lines(lines) do
    lines
    |> Enum.reject(&line_blank?/1)
    |> case do
      [] -> [initial_expense_line_item()]
      kept -> kept
    end
  end

  @doc """
  Returns true if a line item has no meaningful content.
  """
  def line_blank?(line) do
    blank?(line["description"]) and blank?(line["amount"]) and blank?(line["rate"]) and
      blank?(line["item_id"]) and blank?(line["expense_account_id"]) and
      blank?(line["account_id"])
  end

  @doc """
  Ensures there's always one empty line at the end for easy data entry.
  Appends a new empty line if the last line has any content.
  """
  def ensure_trailing_empty_line([]), do: [initial_line_item()]

  def ensure_trailing_empty_line(lines) do
    if line_blank?(List.last(lines)), do: lines, else: lines ++ [initial_line_item()]
  end

  @doc """
  Like `ensure_trailing_empty_line/1` but for expense line items.
  """
  def ensure_trailing_empty_expense_line([]), do: [initial_expense_line_item()]

  def ensure_trailing_empty_expense_line(lines) do
    if line_blank?(List.last(lines)), do: lines, else: lines ++ [initial_expense_line_item()]
  end

  @doc """
  Auto-calculates amount from qty * rate minus discount when rate is present.
  Preserves direct amount edits and only fills blank amounts unless the target
  field is quantity, rate, or discount.
  """
  def auto_calculate_amounts(lines, target \\ nil) do
    case normalize_amount_target(target) do
      {:line_field, index, field} when field in ["quantity", "rate", "discount_amount"] ->
        recalculate_target_line(lines, index, &recalculate_line_amount/1)

      {:line_field, index, "amount"} ->
        recalculate_target_line(lines, index, & &1)

      _other ->
        Enum.map(lines, &maybe_fill_line_amount/1)
    end
  end

  @doc """
  Calculates the total amount from all line items.
  """
  def calculate_total(lines) do
    lines
    |> Enum.reduce(Decimal.new(0), fn line, acc ->
      amount = calculate_line_amount(line)
      Decimal.add(acc, amount)
    end)
  end

  @doc """
  Calculates the amount for a single line item.
  If amount is empty/zero, calculates from quantity * unit_amount.
  """
  def calculate_line_amount(line) do
    amount = parse_decimal(line["amount"])

    # If amount is empty/zero, calculate from quantity * rate
    if Decimal.eq?(amount, 0) do
      qty = parse_decimal(line["quantity"], Decimal.new(1))
      rate = parse_decimal(line["rate"])
      discount = parse_decimal(line["discount_amount"])

      qty
      |> Decimal.mult(rate)
      |> Decimal.sub(discount)
      |> max_decimal(Decimal.new(0))
    else
      amount
    end
  end

  @doc """
  Safely parses a value to a Decimal.
  """
  def parse_decimal(nil), do: Decimal.new(0)
  def parse_decimal(""), do: Decimal.new(0)

  def parse_decimal(value) when is_binary(value) do
    # Strip commas (thousand separators) before parsing
    cleaned = String.replace(value, ",", "")

    case Decimal.parse(cleaned) do
      {decimal, _} -> decimal
      :error -> Decimal.new(0)
    end
  end

  def parse_decimal(value, default) do
    result = parse_decimal(value)
    if Decimal.eq?(result, 0), do: default, else: result
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  defp recalculate_target_line(lines, target_index, target_fun) do
    Enum.with_index(lines, fn line, index ->
      if index == target_index, do: target_fun.(line), else: maybe_fill_line_amount(line)
    end)
  end

  defp maybe_fill_line_amount(line) do
    if blank?(line["amount"]), do: recalculate_line_amount(line), else: line
  end

  defp recalculate_line_amount(line) do
    rate = parse_decimal(line["rate"])

    if Decimal.eq?(rate, 0) do
      line
    else
      amount =
        line["quantity"]
        |> parse_decimal(Decimal.new(1))
        |> Decimal.mult(rate)
        |> Decimal.sub(parse_decimal(line["discount_amount"]))
        |> max_decimal(Decimal.new(0))
        |> Decimal.to_string()

      Map.put(line, "amount", amount)
    end
  end

  defp normalize_amount_target(["lines", index, field])
       when is_binary(index) and field in ["quantity", "rate", "amount", "discount_amount"] do
    case Integer.parse(index) do
      {parsed_index, ""} -> {:line_field, parsed_index, field}
      _ -> :unknown
    end
  end

  defp normalize_amount_target(_target), do: :unknown

  defp max_decimal(a, b), do: if(Decimal.gt?(a, b), do: a, else: b)

  # Grid column classes based on visible fields
  # Drag handle and delete button are outside the grid (flex bookends).
  # Base data fields use 10 columns. Each dimension column adds 2.
  # The description column shrinks to compensate for added columns.
  defp grid_class(assigns) do
    dim_cols = dim_col_count(assigns)

    case 10 + dim_cols do
      10 -> "grid-cols-10"
      12 -> "grid-cols-12"
      14 -> "grid-cols-[repeat(14,minmax(0,1fr))]"
    end
  end

  defp lg_grid_class(assigns) do
    dim_cols = dim_col_count(assigns)

    case 10 + dim_cols do
      10 -> "lg:grid-cols-10"
      12 -> "lg:grid-cols-12"
      14 -> "lg:grid-cols-[repeat(14,minmax(0,1fr))]"
    end
  end

  defp dim_col_count(%{show_class: sc, show_location: sl}) do
    if(sc, do: 2, else: 0) + if(sl, do: 2, else: 0)
  end

  # Description column span depends on what other columns are shown.
  # Starts from the base span for the field combo, then subtracts
  # columns claimed by dimension dropdowns.
  defp desc_span(assigns) do
    base =
      case {assigns.show_item_dropdown, assigns.show_quantity, assigns.show_account} do
        {_, _, true} -> 5
        {true, true, false} -> 3
        {false, true, false} -> 5
        {true, false, false} -> 6
        {false, false, false} -> 8
      end

    "lg:col-span-#{base}"
  end
end
