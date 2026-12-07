# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.AddressBook do
  @moduledoc """
  Shared LiveComponent for address CRUD on customers and vendors.

  Reads from the Address resource and supports listing, adding, editing,
  deleting, and setting default billing/shipping addresses.

  ## Usage

      <.live_component
        module={AddressBook}
        id={"customer-addresses-\#{@customer.id}"}
        tenant={@tenant}
        addressable_type="customer"
        addressable_id={@customer.id}
      />
  """
  use BackfillWeb, :live_component

  alias Backfill.Domains.Finance

  import BackfillWeb.CoreComponents, only: [icon: 1, styled_select: 1]

  @country_options [
    {"United States", "US"},
    {"Canada", "CA"},
    {"United Kingdom", "GB"},
    {"Australia", "AU"},
    {"Germany", "DE"},
    {"France", "FR"},
    {"Japan", "JP"},
    {"Mexico", "MX"},
    {"Brazil", "BR"},
    {"India", "IN"},
    {"China", "CN"},
    {"South Korea", "KR"},
    {"Italy", "IT"},
    {"Spain", "ES"},
    {"Netherlands", "NL"},
    {"Switzerland", "CH"},
    {"Sweden", "SE"},
    {"Ireland", "IE"},
    {"Singapore", "SG"},
    {"New Zealand", "NZ"},
    {"Israel", "IL"}
  ]

  @us_states [
    {"Alabama", "AL"},
    {"Alaska", "AK"},
    {"Arizona", "AZ"},
    {"Arkansas", "AR"},
    {"California", "CA"},
    {"Colorado", "CO"},
    {"Connecticut", "CT"},
    {"Delaware", "DE"},
    {"Florida", "FL"},
    {"Georgia", "GA"},
    {"Hawaii", "HI"},
    {"Idaho", "ID"},
    {"Illinois", "IL"},
    {"Indiana", "IN"},
    {"Iowa", "IA"},
    {"Kansas", "KS"},
    {"Kentucky", "KY"},
    {"Louisiana", "LA"},
    {"Maine", "ME"},
    {"Maryland", "MD"},
    {"Massachusetts", "MA"},
    {"Michigan", "MI"},
    {"Minnesota", "MN"},
    {"Mississippi", "MS"},
    {"Missouri", "MO"},
    {"Montana", "MT"},
    {"Nebraska", "NE"},
    {"Nevada", "NV"},
    {"New Hampshire", "NH"},
    {"New Jersey", "NJ"},
    {"New Mexico", "NM"},
    {"New York", "NY"},
    {"North Carolina", "NC"},
    {"North Dakota", "ND"},
    {"Ohio", "OH"},
    {"Oklahoma", "OK"},
    {"Oregon", "OR"},
    {"Pennsylvania", "PA"},
    {"Rhode Island", "RI"},
    {"South Carolina", "SC"},
    {"South Dakota", "SD"},
    {"Tennessee", "TN"},
    {"Texas", "TX"},
    {"Utah", "UT"},
    {"Vermont", "VT"},
    {"Virginia", "VA"},
    {"Washington", "WA"},
    {"West Virginia", "WV"},
    {"Wisconsin", "WI"},
    {"Wyoming", "WY"},
    {"District of Columbia", "DC"}
  ]

  @ca_provinces [
    {"Alberta", "AB"},
    {"British Columbia", "BC"},
    {"Manitoba", "MB"},
    {"New Brunswick", "NB"},
    {"Newfoundland and Labrador", "NL"},
    {"Northwest Territories", "NT"},
    {"Nova Scotia", "NS"},
    {"Nunavut", "NU"},
    {"Ontario", "ON"},
    {"Prince Edward Island", "PE"},
    {"Quebec", "QC"},
    {"Saskatchewan", "SK"},
    {"Yukon", "YT"}
  ]

  def country_options, do: @country_options
  def state_options("US"), do: @us_states
  def state_options("CA"), do: @ca_provinces
  def state_options(_), do: nil

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:addresses, [])
     |> assign(:editing, nil)
     |> assign(:adding, false)
     |> assign(:form, nil)
     |> assign(:confirm_delete, nil)
     |> assign(:error, nil)}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    socket =
      if changed?(socket, :addressable_id) or socket.assigns.addresses == [] do
        load_addresses(socket)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="bg-base-200/30 rounded-lg border border-neutral overflow-hidden">
      <div class="px-4 py-3 border-b border-neutral bg-base-200/50 flex items-center justify-between">
        <h3 class="text-sm font-medium text-base-content">Addresses</h3>
        <button
          :if={!@adding && !@editing}
          type="button"
          phx-click="add_address"
          phx-target={@myself}
          class="text-xs text-primary hover:underline flex items-center gap-1"
        >
          <.icon name="hero-plus" class="size-3.5" />
          Add
        </button>
      </div>

      <%= if @error do %>
        <div class="mx-4 mt-3 bg-error/10 border border-error/30 rounded-lg px-3 py-2 flex items-start gap-2">
          <span class="hero-exclamation-triangle size-4 text-error shrink-0 mt-0.5" />
          <p class="text-xs text-error">{@error}</p>
        </div>
      <% end %>

      <div class="p-4 space-y-3">
        <%= if @adding do %>
          <.address_form form={@form} myself={@myself} mode={:add} />
        <% end %>

        <%= if Enum.empty?(@addresses) && !@adding do %>
          <p class="text-sm text-base-content/50 text-center py-4">No addresses on file</p>
        <% end %>

        <%= for address <- @addresses do %>
          <%= if @editing && @editing.id == address.id do %>
            <.address_form form={@form} myself={@myself} mode={:edit} />
          <% else %>
            <.address_card
              address={address}
              myself={@myself}
              confirm_delete={@confirm_delete}
              show_actions={!@adding && !@editing}
            />
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # ============================================================================
  # Sub-components
  # ============================================================================

  attr(:address, :map, required: true)
  attr(:myself, :any, required: true)
  attr(:confirm_delete, :any, required: true)
  attr(:show_actions, :boolean, default: true)

  defp address_card(assigns) do
    assigns = assign(assigns, :country_name, country_name(assigns.address.country))

    ~H"""
    <div class="bg-base-100 rounded-lg border border-neutral/50 p-3">
      <div class="flex items-start justify-between gap-2">
        <div class="flex-1 min-w-0">
          <div class="flex items-center gap-2 flex-wrap mb-1">
            <%= if @address.label do %>
              <span class="text-sm font-medium text-base-content">{@address.label}</span>
            <% end %>
            <%= if @address.is_default_billing do %>
              <span class="inline-flex items-center px-1.5 py-0.5 text-[10px] font-medium rounded bg-success/15 text-success border border-success/20">
                Default Billing
              </span>
            <% end %>
            <%= if @address.is_default_shipping do %>
              <span class="inline-flex items-center px-1.5 py-0.5 text-[10px] font-medium rounded bg-info/15 text-info border border-info/20">
                Default Shipping
              </span>
            <% end %>
          </div>
          <div class="text-sm text-base-content/70">
            <%= if @address.addressee do %>
              <p class="font-medium text-base-content">{@address.addressee}</p>
            <% end %>
            <%= if @address.attention do %>
              <p>Attn: {@address.attention}</p>
            <% end %>
            <%= if @address.line1 do %>
              <p>{@address.line1}</p>
            <% end %>
            <%= if @address.line2 do %>
              <p>{@address.line2}</p>
            <% end %>
            <%= if @address.line3 do %>
              <p>{@address.line3}</p>
            <% end %>
            <p>
              {[@address.city, format_state(@address.state, @address.country), @address.postal_code] |> Enum.filter(& &1) |> Enum.join(", ")}
            </p>
            <%= if @country_name do %>
              <p>{@country_name}</p>
            <% end %>
            <%= if @address.phone do %>
              <p class="text-xs text-base-content/50 mt-1">{@address.phone}</p>
            <% end %>
          </div>
        </div>

        <div :if={@show_actions} class="flex items-center gap-1 shrink-0">
          <button
            type="button"
            phx-click="edit_address"
            phx-value-id={@address.id}
            phx-target={@myself}
            class="p-1 rounded hover:bg-base-200 text-base-content/50 hover:text-base-content transition"
            title="Edit"
          >
            <.icon name="hero-pencil-square" class="size-3.5" />
          </button>
          <%= if @confirm_delete == @address.id do %>
            <button
              type="button"
              phx-click="confirm_delete"
              phx-value-id={@address.id}
              phx-target={@myself}
              class="px-2 py-0.5 text-xs font-medium rounded bg-error/10 text-error hover:bg-error/20 transition"
            >
              Confirm
            </button>
            <button
              type="button"
              phx-click="cancel"
              phx-target={@myself}
              class="px-2 py-0.5 text-xs font-medium rounded bg-base-200 text-base-content/60 hover:bg-base-300 transition"
            >
              Cancel
            </button>
          <% else %>
            <button
              type="button"
              phx-click="delete_address"
              phx-value-id={@address.id}
              phx-target={@myself}
              class="p-1 rounded hover:bg-error/10 text-base-content/50 hover:text-error transition"
              title="Delete"
            >
              <.icon name="hero-trash" class="size-3.5" />
            </button>
          <% end %>
        </div>
      </div>

      <div :if={@show_actions} class="mt-2 flex gap-3">
        <button
          :if={!@address.is_default_billing}
          type="button"
          phx-click="set_default_billing"
          phx-value-id={@address.id}
          phx-target={@myself}
          class="text-[11px] text-primary hover:underline"
        >
          Set as Default Billing
        </button>
        <button
          :if={!@address.is_default_shipping}
          type="button"
          phx-click="set_default_shipping"
          phx-value-id={@address.id}
          phx-target={@myself}
          class="text-[11px] text-primary hover:underline"
        >
          Set as Default Shipping
        </button>
      </div>
    </div>
    """
  end

  attr(:form, :any, required: true)
  attr(:myself, :any, required: true)
  attr(:mode, :atom, required: true)

  defp address_form(assigns) do
    country = assigns.form[:country].value
    state_opts = state_options(country)
    assigns = assign(assigns, :state_options, state_opts)

    ~H"""
    <div class="bg-base-100 rounded-lg border border-primary/30 p-3">
      <h4 class="text-xs font-medium text-base-content/60 mb-3">
        {if @mode == :add, do: "New Address", else: "Edit Address"}
      </h4>
      <.form for={@form} phx-change="validate" phx-submit="save_address" phx-target={@myself} class="space-y-3">
        <div class="grid grid-cols-2 gap-3">
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Label</label>
            <input
              type="text"
              name="address[label]"
              value={@form[:label].value}
              placeholder="e.g., Main Office"
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
          <div>
            <.styled_select
              name="address[address_type]"
              value={@form[:address_type].value}
              options={[{"Billing", "billing"}, {"Shipping", "shipping"}, {"Remit To", "remit_to"}, {"Physical", "physical"}, {"Mailing", "mailing"}]}
              prompt="Select type..."
              label="Type"
              class="!py-1.5 !text-xs"
            />
          </div>
        </div>

        <div class="grid grid-cols-2 gap-3">
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Addressee</label>
            <input
              type="text"
              name="address[addressee]"
              value={@form[:addressee].value}
              placeholder="Printed on the address"
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Attention</label>
            <input
              type="text"
              name="address[attention]"
              value={@form[:attention].value}
              placeholder="e.g., Accounts Payable"
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
        </div>

        <div>
          <label class="block text-xs font-medium text-base-content/70 mb-1">Street Address</label>
          <input
            type="text"
            name="address[line1]"
            value={@form[:line1].value}
            class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>

        <div class="grid grid-cols-2 gap-3">
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Line 2</label>
            <input
              type="text"
              name="address[line2]"
              value={@form[:line2].value}
              placeholder="Suite, unit, floor..."
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Line 3</label>
            <input
              type="text"
              name="address[line3]"
              value={@form[:line3].value}
              placeholder="Building, etc."
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
        </div>

        <div>
          <.styled_select
            name="address[country]"
            value={@form[:country].value}
            options={country_options()}
            prompt="Select country..."
            label="Country"
            class="!py-1.5 !text-xs"
          />
        </div>

        <div class="grid grid-cols-3 gap-3">
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">City</label>
            <input
              type="text"
              name="address[city]"
              value={@form[:city].value}
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
          <div>
            <%= if @state_options do %>
              <.styled_select
                name="address[state]"
                value={@form[:state].value}
                options={@state_options}
                prompt="Select..."
                label="State/Region"
                class="!py-1.5 !text-xs"
              />
            <% else %>
              <label class="block text-xs font-medium text-base-content/70 mb-1">State/Region</label>
              <input
                type="text"
                name="address[state]"
                value={@form[:state].value}
                class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            <% end %>
          </div>
          <div>
            <label class="block text-xs font-medium text-base-content/70 mb-1">Postal Code</label>
            <input
              type="text"
              name="address[postal_code]"
              value={@form[:postal_code].value}
              class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>
        </div>

        <div>
          <label class="block text-xs font-medium text-base-content/70 mb-1">Phone</label>
          <input
            type="tel"
            name="address[phone]"
            value={@form[:phone].value}
            class="w-full px-2.5 py-1.5 text-xs border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
          />
        </div>

        <div class="flex flex-wrap gap-4">
          <label class="flex items-center gap-2 text-xs text-base-content/70">
            <input
              type="checkbox"
              name="address[is_default_billing]"
              value="true"
              checked={@form[:is_default_billing].value in ["true", true]}
              class="w-3.5 h-3.5 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            Default Billing
          </label>
          <label class="flex items-center gap-2 text-xs text-base-content/70">
            <input
              type="checkbox"
              name="address[is_default_shipping]"
              value="true"
              checked={@form[:is_default_shipping].value in ["true", true]}
              class="w-3.5 h-3.5 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            Default Shipping
          </label>
          <label class="flex items-center gap-2 text-xs text-base-content/70">
            <input
              type="checkbox"
              name="address[is_residential]"
              value="true"
              checked={@form[:is_residential].value in ["true", true]}
              class="w-3.5 h-3.5 text-primary border-neutral rounded focus:ring-2 focus:ring-primary"
            />
            Residential
          </label>
        </div>

        <div class="flex justify-end gap-2 pt-1">
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="px-3 py-1.5 text-xs font-medium rounded-lg bg-base-200 hover:bg-base-300 transition"
          >
            Cancel
          </button>
          <button
            type="submit"
            class="px-3 py-1.5 text-xs font-medium rounded-lg bg-primary text-primary-content hover:bg-primary/90 transition"
          >
            Save
          </button>
        </div>
      </.form>
    </div>
    """
  end

  # ============================================================================
  # Event Handlers
  # ============================================================================

  @impl true
  def handle_event("add_address", _params, socket) do
    {:noreply,
     socket
     |> assign(:adding, true)
     |> assign(:editing, nil)
     |> assign(:confirm_delete, nil)
     |> assign(:error, nil)
     |> assign(:form, to_form(default_form_data()))}
  end

  @impl true
  def handle_event("edit_address", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.addresses, &(to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      address ->
        form_data = %{
          "label" => address.label,
          "address_type" => address.address_type,
          "addressee" => address.addressee,
          "attention" => address.attention,
          "line1" => address.line1,
          "line2" => address.line2,
          "line3" => address.line3,
          "city" => address.city,
          "state" => address.state,
          "postal_code" => address.postal_code,
          "country" => address.country,
          "phone" => address.phone,
          "is_default_billing" => to_string(address.is_default_billing),
          "is_default_shipping" => to_string(address.is_default_shipping),
          "is_residential" => to_string(address.is_residential || false)
        }

        {:noreply,
         socket
         |> assign(:editing, address)
         |> assign(:adding, false)
         |> assign(:confirm_delete, nil)
         |> assign(:error, nil)
         |> assign(:form, to_form(form_data))}
    end
  end

  @impl true
  def handle_event("validate", %{"address" => params}, socket) do
    params = normalize_checkboxes(params)

    # Clear state when country changes to one with a dropdown (avoids stale free-text)
    params =
      if changed_country?(socket.assigns.form, params) && state_options(params["country"]) do
        Map.put(params, "state", "")
      else
        params
      end

    {:noreply, socket |> assign(:form, to_form(params)) |> assign(:error, nil)}
  end

  @impl true
  def handle_event("save_address", %{"address" => params}, socket) do
    params = normalize_checkboxes(params)
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]

    if socket.assigns.editing do
      update_existing_address(socket, params, tenant, actor)
    else
      create_new_address(socket, params, tenant, actor)
    end
  end

  @impl true
  def handle_event("delete_address", %{"id" => id}, socket) do
    {:noreply, assign(socket, :confirm_delete, id)}
  end

  @impl true
  def handle_event("confirm_delete", %{"id" => id}, socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]

    case Finance.get_address(id, tenant: tenant.id, actor: actor) do
      {:ok, address} ->
        case Finance.destroy_address(address, tenant: tenant.id, actor: actor) do
          :ok ->
            socket = socket |> assign(:confirm_delete, nil) |> load_addresses()
            send(self(), {:addresses_updated, socket.assigns.addressable_id})
            {:noreply, socket}

          {:error, _reason} ->
            {:noreply, assign(socket, error: "Failed to delete address", confirm_delete: nil)}
        end

      {:error, _} ->
        {:noreply, assign(socket, error: "Address not found", confirm_delete: nil)}
    end
  end

  @impl true
  def handle_event("set_default_billing", %{"id" => id}, socket) do
    set_default(socket, id, :is_default_billing)
  end

  @impl true
  def handle_event("set_default_shipping", %{"id" => id}, socket) do
    set_default(socket, id, :is_default_shipping)
  end

  @impl true
  def handle_event("cancel", _params, socket) do
    {:noreply,
     socket
     |> assign(:adding, false)
     |> assign(:editing, nil)
     |> assign(:confirm_delete, nil)
     |> assign(:form, nil)
     |> assign(:error, nil)}
  end

  # ============================================================================
  # Private Functions
  # ============================================================================

  defp load_addresses(socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]

    case Finance.list_addresses_for_entity(
           socket.assigns.addressable_type,
           socket.assigns.addressable_id,
           tenant: tenant.id,
           actor: actor
         ) do
      {:ok, addresses} -> assign(socket, :addresses, addresses)
      {:error, _} -> assign(socket, :addresses, [])
    end
  end

  defp create_new_address(socket, params, tenant, actor) do
    attrs = %{
      tenant_id: tenant.id,
      addressable_type: socket.assigns.addressable_type,
      addressable_id: socket.assigns.addressable_id,
      label: presence(params["label"]),
      address_type: presence(params["address_type"]),
      is_default_billing: params["is_default_billing"] == "true",
      is_default_shipping: params["is_default_shipping"] == "true",
      is_residential: params["is_residential"] == "true",
      addressee: presence(params["addressee"]),
      attention: presence(params["attention"]),
      line1: presence(params["line1"]),
      line2: presence(params["line2"]),
      line3: presence(params["line3"]),
      city: presence(params["city"]),
      state: presence(params["state"]),
      postal_code: presence(params["postal_code"]),
      country: presence(params["country"]),
      phone: presence(params["phone"]),
      source_system: "manual",
      source_id: "manual-#{socket.assigns.addressable_id}-#{System.system_time(:millisecond)}"
    }

    case Finance.create_address(attrs, tenant: tenant.id, actor: actor) do
      {:ok, _address} ->
        socket =
          socket
          |> assign(:adding, false)
          |> assign(:form, nil)
          |> assign(:error, nil)
          |> load_addresses()

        send(self(), {:addresses_updated, socket.assigns.addressable_id})
        {:noreply, socket}

      {:error, error} ->
        {:noreply, assign(socket, :error, "Failed to save: #{format_error(error)}")}
    end
  end

  defp update_existing_address(socket, params, tenant, actor) do
    address = socket.assigns.editing

    attrs = %{
      label: presence(params["label"]),
      address_type: presence(params["address_type"]),
      is_default_billing: params["is_default_billing"] == "true",
      is_default_shipping: params["is_default_shipping"] == "true",
      is_residential: params["is_residential"] == "true",
      addressee: presence(params["addressee"]),
      attention: presence(params["attention"]),
      line1: presence(params["line1"]),
      line2: presence(params["line2"]),
      line3: presence(params["line3"]),
      city: presence(params["city"]),
      state: presence(params["state"]),
      postal_code: presence(params["postal_code"]),
      country: presence(params["country"]),
      phone: presence(params["phone"])
    }

    case Finance.update_address(address, attrs, tenant: tenant.id, actor: actor) do
      {:ok, _address} ->
        socket =
          socket
          |> assign(:editing, nil)
          |> assign(:form, nil)
          |> assign(:error, nil)
          |> load_addresses()

        send(self(), {:addresses_updated, socket.assigns.addressable_id})
        {:noreply, socket}

      {:error, error} ->
        {:noreply, assign(socket, :error, "Failed to save: #{format_error(error)}")}
    end
  end

  defp set_default(socket, id, field) do
    tenant = socket.assigns.tenant
    actor = socket.assigns[:actor]

    case Finance.get_address(id, tenant: tenant.id, actor: actor) do
      {:ok, address} ->
        attrs = %{field => true}

        case Finance.update_address(address, attrs, tenant: tenant.id, actor: actor) do
          {:ok, _} ->
            socket = load_addresses(socket)
            send(self(), {:addresses_updated, socket.assigns.addressable_id})
            {:noreply, socket}

          {:error, error} ->
            {:noreply, assign(socket, :error, "Failed to update: #{format_error(error)}")}
        end

      {:error, _} ->
        {:noreply, assign(socket, :error, "Address not found")}
    end
  end

  defp default_form_data do
    %{
      "label" => "",
      "address_type" => "",
      "addressee" => "",
      "attention" => "",
      "line1" => "",
      "line2" => "",
      "line3" => "",
      "city" => "",
      "state" => "",
      "postal_code" => "",
      "country" => "US",
      "phone" => "",
      "is_default_billing" => "false",
      "is_default_shipping" => "false",
      "is_residential" => "false"
    }
  end

  defp normalize_checkboxes(params) do
    params
    |> Map.put_new("is_default_billing", "false")
    |> Map.put_new("is_default_shipping", "false")
    |> Map.put_new("is_residential", "false")
  end

  defp changed_country?(form, params) do
    form && form.source["country"] != params["country"]
  end

  defp country_name(nil), do: nil
  defp country_name(""), do: nil

  defp country_name(code) do
    case Enum.find(@country_options, fn {_name, c} -> c == code end) do
      {name, _} -> name
      nil -> code
    end
  end

  defp format_state(nil, _country), do: nil
  defp format_state("", _country), do: nil

  defp format_state(code, country) when country in ["US", "CA"] do
    opts = state_options(country) || []

    case Enum.find(opts, fn {_name, c} -> c == code end) do
      {name, _} -> name
      nil -> code
    end
  end

  defp format_state(value, _country), do: value

  defp presence(nil), do: nil
  defp presence(""), do: nil
  defp presence(value), do: value

  defp format_error(%Ash.Error.Invalid{} = error) do
    Enum.map_join(error.errors, ", ", fn e -> e.message end)
  end

  defp format_error(error), do: inspect(error)
end
