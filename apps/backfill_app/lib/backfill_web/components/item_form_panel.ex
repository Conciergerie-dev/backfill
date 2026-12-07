# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ItemFormPanel do
  @moduledoc """
  Shared LiveComponent for creating/editing items.

  Can be used inline in a slide-out panel or embedded in other views.
  Sends `{:item_created, item}` or `{:item_updated, item}` to parent on success.

  ## Usage

      <.live_component
        module={ItemFormPanel}
        id="item-form"
        tenant={@tenant}
        on_cancel="close_item_panel"
      />
  """
  use BackfillWeb, :live_component

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Helpers.AccountOptions

  import BackfillWeb.CoreComponents, only: [styled_select: 1]

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:form, to_form(default_form_data()))
     |> assign(:revenue_accounts, [])
     |> assign(:expense_accounts, [])
     |> assign(:asset_accounts, [])
     |> assign(:accounts_loaded, false)
     |> assign(:submitting, false)
     |> assign(:error, nil)}
  end

  @impl true
  def update(%{account_selected: %{id: account_id, transaction_id: field}}, socket) do
    form_data = Map.put(socket.assigns.form.source, field, account_id)
    {:ok, assign(socket, :form, to_form(form_data))}
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)

    # Load accounts if tenant is provided and accounts not yet loaded
    socket =
      if assigns[:tenant] && !socket.assigns.accounts_loaded do
        load_accounts(socket)
      else
        socket
      end

    # Prefill the name (e.g. text the user already typed into a line-item
    # combobox) once per distinct value, never clobbering user edits.
    initial_name = assigns[:initial_name]

    socket =
      if is_binary(initial_name) and initial_name != "" and
           initial_name != socket.assigns[:applied_initial_name] and
           socket.assigns.form.source["name"] in [nil, ""] do
        socket
        |> assign(:form, to_form(Map.put(socket.assigns.form.source, "name", initial_name)))
        |> assign(:applied_initial_name, initial_name)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col h-full">
      <div class="flex-1 overflow-y-auto p-6">
        <%= if @error do %>
          <div class="mb-4 bg-error/10 border border-error/30 rounded-lg px-4 py-3 flex items-start gap-2">
            <span class="hero-exclamation-triangle size-5 text-error shrink-0 mt-0.5" />
            <p class="text-sm text-error">{@error}</p>
          </div>
        <% end %>
        <.form for={@form} phx-change="validate" phx-submit="save" phx-target={@myself} class="space-y-6">
          <%!-- Basic Information --%>
          <div class="space-y-4">
            <h3 class="text-sm font-medium text-base-content/60">Basic Information</h3>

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
          <div class="space-y-4">
            <h3 class="text-sm font-medium text-base-content/60">Sales & Purchasing</h3>

            <div class="flex items-start gap-3">
              <input
                type="checkbox"
                name="item[is_sold]"
                id={"#{@id}-is_sold"}
                value="true"
                checked={@form[:is_sold].value == "true"}
                class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
              />
              <label for={"#{@id}-is_sold"} class="text-sm text-base-content">
                I sell this product/service
              </label>
            </div>

            <%= if @form[:is_sold].value == "true" do %>
              <div class="ml-7 grid grid-cols-2 gap-4">
                <div>
                  <label class="block text-sm font-medium text-base-content/70 mb-1">
                    Income Account <span class="text-error">*</span>
                  </label>
                  <.live_component
                    module={SearchableSelect}
                    id={"#{@id}-revenue-account-select"}
                    name="item[revenue_account_id]"
                    value={@form[:revenue_account_id].value}
                    options={@revenue_accounts}
                    placeholder="Select account..."
                    on_select="account_selected"
                    transaction_id="revenue_account_id"
                    allow_clear={true}
                    add_new_label="Add new account"
                    add_new_event="show_account_panel"
                    class="text-sm"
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
                id={"#{@id}-is_purchased"}
                value="true"
                checked={@form[:is_purchased].value == "true"}
                class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
              />
              <label for={"#{@id}-is_purchased"} class="text-sm text-base-content">
                I purchase this product/service
              </label>
            </div>

            <%= if @form[:is_purchased].value == "true" and @form[:track_inventory].value != "true" do %>
              <div class="ml-7 grid grid-cols-2 gap-4">
                <div>
                  <label class="block text-sm font-medium text-base-content/70 mb-1">
                    Expense Account <span class="text-error">*</span>
                  </label>
                  <.live_component
                    module={SearchableSelect}
                    id={"#{@id}-expense-account-select"}
                    name="item[expense_account_id]"
                    value={@form[:expense_account_id].value}
                    options={@expense_accounts}
                    placeholder="Select account..."
                    on_select="account_selected"
                    transaction_id="expense_account_id"
                    allow_clear={true}
                    add_new_label="Add new account"
                    add_new_event="show_account_panel"
                    class="text-sm"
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
            <div class="space-y-4">
              <h3 class="text-sm font-medium text-base-content/60">Inventory</h3>

              <div class="flex items-start gap-3">
                <input
                  type="checkbox"
                  name="item[track_inventory]"
                  id={"#{@id}-track_inventory"}
                  value="true"
                  checked={@form[:track_inventory].value == "true"}
                  class="mt-1 w-4 h-4 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
                />
                <label for={"#{@id}-track_inventory"} class="text-sm text-base-content">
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
                      <.live_component
                        module={SearchableSelect}
                        id={"#{@id}-asset-account-select"}
                        name="item[asset_account_id]"
                        value={@form[:asset_account_id].value}
                        options={@asset_accounts}
                        placeholder="Select account..."
                        on_select="account_selected"
                        transaction_id="asset_account_id"
                        allow_clear={true}
                        add_new_label="Add new account"
                        add_new_event="show_account_panel"
                        class="text-sm"
                      />
                    </div>
                    <div>
                      <label class="block text-sm font-medium text-base-content/70 mb-1">
                        COGS Account <span class="text-error">*</span>
                      </label>
                      <.live_component
                        module={SearchableSelect}
                        id={"#{@id}-cogs-account-select"}
                        name="item[cogs_account_id]"
                        value={@form[:cogs_account_id].value}
                        options={@expense_accounts}
                        placeholder="Select account..."
                        on_select="account_selected"
                        transaction_id="cogs_account_id"
                        allow_clear={true}
                        add_new_label="Add new account"
                        add_new_event="show_account_panel"
                        class="text-sm"
                      />
                    </div>
                  </div>
                </div>
              <% end %>
            </div>
          <% end %>

          <%!-- Hidden submit for form --%>
          <input type="submit" class="hidden" />
        </.form>
      </div>

      <%!-- Footer --%>
      <div class="flex-shrink-0 flex justify-end gap-3 px-6 py-4 border-t border-neutral bg-base-100">
        <button
          type="button"
          phx-click={@on_cancel}
          class="px-4 py-2 text-sm font-medium rounded-full bg-base-300 hover:bg-base-200 transition"
        >
          Cancel
        </button>
        <button
          type="button"
          phx-click="save"
          phx-target={@myself}
          disabled={@submitting}
          class="px-4 py-2 text-sm font-medium rounded-full bg-primary text-primary-content hover:bg-primary/90 transition disabled:opacity-50"
        >
          <%= if @submitting, do: "Saving...", else: "Save Item" %>
        </button>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("validate", %{"item" => params}, socket) do
    params = normalize_checkboxes(params)
    {:noreply, socket |> assign(:form, to_form(params)) |> assign(:error, nil)}
  end

  @impl true
  def handle_event("save", _params, socket) do
    socket = assign(socket, :submitting, true)
    params = socket.assigns.form.source
    tenant = socket.assigns.tenant

    case validate_params(params) do
      {:ok, _} ->
        case create_item(params, tenant, socket.assigns[:actor]) do
          {:ok, item} ->
            send(self(), {:item_created, item})
            {:noreply, assign(socket, :submitting, false)}

          {:error, error} ->
            {:noreply,
             socket
             |> assign(:submitting, false)
             |> assign(:error, "Failed to create item: #{format_error(error)}")}
        end

      {:error, message} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> assign(:error, message)}
    end
  end

  # ============================================================================
  # Private Functions
  # ============================================================================

  defp load_accounts(socket) do
    tenant = socket.assigns.tenant

    case Ledger.list_canonical_accounts(tenant: tenant.id) do
      {:ok, accounts} ->
        socket
        |> assign(
          :revenue_accounts,
          AccountOptions.hierarchical_account_options(accounts, filter_types: ["revenue"])
        )
        |> assign(
          :expense_accounts,
          AccountOptions.hierarchical_account_options(accounts, filter_types: ["expense"])
        )
        |> assign(
          :asset_accounts,
          AccountOptions.hierarchical_account_options(accounts, filter_types: ["asset"])
        )
        |> assign(:accounts_loaded, true)

      _ ->
        socket
    end
  end

  defp default_form_data do
    %{
      "name" => "",
      "sku" => "",
      "item_type" => "service",
      "description" => "",
      "unit_label" => "",
      "is_sold" => "true",
      "is_purchased" => "false",
      "track_inventory" => "false",
      "unit_price" => "",
      "purchase_cost" => "",
      "revenue_account_id" => "",
      "expense_account_id" => "",
      "asset_account_id" => "",
      "cogs_account_id" => ""
    }
  end

  defp normalize_checkboxes(params) do
    params
    |> Map.put_new("is_sold", "false")
    |> Map.put_new("is_purchased", "false")
    |> Map.put_new("track_inventory", "false")
  end

  defp validate_params(params) do
    cond do
      blank?(params["name"]) ->
        {:error, "Name is required"}

      params["is_sold"] == "true" && blank?(params["revenue_account_id"]) ->
        {:error, "Revenue account is required when item is sold"}

      params["is_purchased"] == "true" && params["track_inventory"] != "true" &&
          blank?(params["expense_account_id"]) ->
        {:error, "Expense account is required for purchased items"}

      params["track_inventory"] == "true" && blank?(params["asset_account_id"]) ->
        {:error, "Asset account is required for inventory items"}

      params["track_inventory"] == "true" && blank?(params["cogs_account_id"]) ->
        {:error, "COGS account is required for inventory items"}

      true ->
        {:ok, params}
    end
  end

  defp create_item(params, tenant, actor) do
    canonical = %{
      "source_system" => "manual",
      "source_id" => "manual-#{System.system_time(:millisecond)}",
      "name" => params["name"],
      "sku" => presence(params["sku"]),
      "item_type" => params["item_type"] || "service",
      "description" => presence(params["description"]),
      "unit_label" => presence(params["unit_label"]),
      "is_sold" => params["is_sold"] == "true",
      "is_purchased" => params["is_purchased"] == "true",
      "track_inventory" => params["track_inventory"] == "true",
      "unit_price" => presence(params["unit_price"]),
      "purchase_cost" => presence(params["purchase_cost"]),
      "revenue_account_id" => presence(params["revenue_account_id"]),
      "expense_account_id" => presence(params["expense_account_id"]),
      "asset_account_id" => presence(params["asset_account_id"]),
      "cogs_account_id" => presence(params["cogs_account_id"]),
      "active" => true
    }

    Finance.create_canonical_item(
      %{tenant_id: tenant.id, canonical: canonical},
      tenant: tenant.id,
      actor: actor
    )
  end

  defp presence(nil), do: nil
  defp presence(""), do: nil
  defp presence(value), do: value

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  defp format_error(%Ash.Error.Invalid{} = error) do
    error.errors
    |> Enum.map_join(", ", fn e -> e.message end)
  end

  defp format_error(error), do: inspect(error)
end
