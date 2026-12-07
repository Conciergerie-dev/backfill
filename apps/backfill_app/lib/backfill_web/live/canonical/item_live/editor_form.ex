# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.ItemLive.EditorForm do
  @moduledoc false
  use BackfillWeb, :html

  alias BackfillWeb.Components.SearchableSelect

  # ============================================================================
  # Item Form Component
  # ============================================================================

  attr(:form, :any, required: true)
  attr(:revenue_account_options, :list, default: [])
  attr(:expense_account_options, :list, default: [])
  attr(:asset_account_options, :list, default: [])
  attr(:editing, :boolean, default: false)

  def item_form(assigns) do
    ~H"""
    <div class="p-6">
      <.form for={@form} id="item-form" phx-change="validate" phx-submit="save" class="space-y-6">
        <%!-- Basic Information --%>
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4 space-y-4">
          <h3 class="text-sm font-medium text-base-content">Basic Information</h3>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">
              Name <span class="text-error">*</span>
            </label>
            <input
              type="text"
              name="item[name]"
              value={@form[:name].value}
              required
              placeholder="e.g., Consulting Services"
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>

          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">SKU / Code</label>
              <input
                type="text"
                name="item[sku]"
                value={@form[:sku].value}
                placeholder="e.g., CONSULT-001"
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Item Type <span class="text-error">*</span>
              </label>
              <.styled_select
                name="item[item_type]"
                value={@form[:item_type].value}
                options={[{"Service", "service"}, {"Product", "good"}]}
                required
              />
            </div>
          </div>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">Description</label>
            <textarea
              name="item[description]"
              rows="2"
              placeholder="Detailed description..."
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            ><%= @form[:description].value %></textarea>
          </div>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">Unit Label</label>
            <input
              type="text"
              name="item[unit_label]"
              value={@form[:unit_label].value}
              placeholder="e.g., hour, each, unit"
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
        </div>

        <%!-- Sales & Purchasing --%>
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4 space-y-4">
          <h3 class="text-sm font-medium text-base-content">Sales & Purchasing</h3>

          <div class="flex items-start gap-3">
            <input
              type="checkbox"
              name="item[is_sold]"
              id="is_sold"
              value="true"
              checked={@form[:is_sold].value == "true"}
              class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            <label for="is_sold" class="text-sm text-base-content">
              I sell this product/service
            </label>
          </div>

          <%= if @form[:is_sold].value == "true" do %>
            <div class="ml-7 grid grid-cols-2 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content/70 mb-1">
                  Income Account <span class="text-error">*</span>
                </label>
                <.account_select
                  id="revenue-account-select"
                  name="item[revenue_account_id]"
                  field="revenue_account_id"
                  value={@form[:revenue_account_id].value}
                  options={@revenue_account_options}
                />
              </div>
              <div>
                <label class="block text-sm font-medium text-base-content/70 mb-1">Sales Price</label>
                <input
                  type="number"
                  step="0.01"
                  name="item[unit_price]"
                  value={@form[:unit_price].value}
                  placeholder="0.00"
                  class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                />
              </div>
            </div>
          <% end %>

          <div class="flex items-start gap-3">
            <input
              type="checkbox"
              name="item[is_purchased]"
              id="is_purchased"
              value="true"
              checked={@form[:is_purchased].value == "true"}
              class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            <label for="is_purchased" class="text-sm text-base-content">
              I purchase this product/service
            </label>
          </div>

          <%= if @form[:is_purchased].value == "true" and @form[:track_inventory].value != "true" do %>
            <div class="ml-7 grid grid-cols-2 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content/70 mb-1">
                  Expense Account <span class="text-error">*</span>
                </label>
                <.account_select
                  id="expense-account-select"
                  name="item[expense_account_id]"
                  field="expense_account_id"
                  value={@form[:expense_account_id].value}
                  options={@expense_account_options}
                />
              </div>
              <div>
                <label class="block text-sm font-medium text-base-content/70 mb-1">
                  Purchase Cost
                </label>
                <input
                  type="number"
                  step="0.01"
                  name="item[purchase_cost]"
                  value={@form[:purchase_cost].value}
                  placeholder="0.00"
                  class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                />
              </div>
            </div>
          <% end %>
        </div>

        <%!-- Inventory (only for goods) --%>
        <%= if @form[:item_type].value == "good" do %>
          <div class="bg-base-200/30 rounded-lg border border-neutral p-4 space-y-4">
            <h3 class="text-sm font-medium text-base-content">Inventory</h3>

            <div class="flex items-start gap-3">
              <input
                type="checkbox"
                name="item[track_inventory]"
                id="track_inventory"
                value="true"
                checked={@form[:track_inventory].value == "true"}
                class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
              />
              <label for="track_inventory" class="text-sm text-base-content">
                Track quantity on hand
              </label>
            </div>

            <%= if @form[:track_inventory].value == "true" do %>
              <div class="ml-7 space-y-4">
                <div class="grid grid-cols-2 gap-4">
                  <div>
                    <label class="block text-sm font-medium text-base-content/70 mb-1">
                      Inventory Asset Account <span class="text-error">*</span>
                    </label>
                    <.account_select
                      id="asset-account-select"
                      name="item[asset_account_id]"
                      field="asset_account_id"
                      value={@form[:asset_account_id].value}
                      options={@asset_account_options}
                    />
                  </div>
                  <div>
                    <label class="block text-sm font-medium text-base-content/70 mb-1">
                      COGS Account <span class="text-error">*</span>
                    </label>
                    <.account_select
                      id="cogs-account-select"
                      name="item[cogs_account_id]"
                      field="cogs_account_id"
                      value={@form[:cogs_account_id].value}
                      options={@expense_account_options}
                    />
                  </div>
                </div>

                <div class="grid grid-cols-2 gap-4">
                  <div>
                    <label class="block text-sm font-medium text-base-content/70 mb-1">
                      Quantity on Hand
                    </label>
                    <input
                      type="number"
                      step="0.01"
                      name="item[quantity_on_hand]"
                      value={@form[:quantity_on_hand].value}
                      placeholder="0"
                      class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                    />
                  </div>
                  <div>
                    <label class="block text-sm font-medium text-base-content/70 mb-1">
                      Reorder Point
                    </label>
                    <input
                      type="number"
                      step="0.01"
                      name="item[reorder_point]"
                      value={@form[:reorder_point].value}
                      placeholder="0"
                      class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                    />
                  </div>
                </div>

                <%= if @form[:is_purchased].value == "true" do %>
                  <div>
                    <label class="block text-sm font-medium text-base-content/70 mb-1">
                      Purchase Cost
                    </label>
                    <input
                      type="number"
                      step="0.01"
                      name="item[purchase_cost]"
                      value={@form[:purchase_cost].value}
                      placeholder="0.00"
                      class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                    />
                  </div>
                <% end %>
              </div>
            <% end %>
          </div>
        <% end %>

        <%!-- Status --%>
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4 space-y-4">
          <h3 class="text-sm font-medium text-base-content">Status</h3>
          <div class="flex items-center gap-3">
            <input
              type="checkbox"
              name="item[active]"
              id="active"
              value="true"
              checked={@form[:active].value == "true"}
              class="w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            <label for="active" class="text-sm text-base-content">Active</label>
          </div>
        </div>

        <%= if @editing do %>
          <div class="pt-4 border-t border-neutral">
            <button
              type="button"
              phx-click="delete_item"
              data-confirm="Are you sure you want to delete this item?"
              class="btn btn-ghost btn-sm text-error"
            >
              Delete Item
            </button>
          </div>
        <% end %>
      </.form>
    </div>
    """
  end

  # ============================================================================
  # Account Select Helper Component
  # ============================================================================

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:field, :string, required: true)
  attr(:value, :any, default: nil)
  attr(:options, :list, default: [])

  defp account_select(assigns) do
    ~H"""
    <.live_component
      module={SearchableSelect}
      id={@id}
      name={@name}
      value={@value}
      options={@options}
      placeholder="Search accounts..."
      on_select="account_selected"
      transaction_id={@field}
      allow_clear={true}
      class="text-sm"
    />
    """
  end
end
