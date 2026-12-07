# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.PartyCreatorPane do
  @moduledoc """
  Shared slide-out pane for creating customers and vendors inline.
  """
  use BackfillWeb, :live_component

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias BackfillWeb.Components.SlideOutPanel

  def component_id, do: "party-creator-pane"

  def open(socket, attrs) do
    Phoenix.LiveView.send_update(
      __MODULE__,
      Keyword.merge(
        [
          id: component_id(),
          action: :open,
          tenant: socket.assigns.tenant,
          actor: socket.assigns[:actor]
        ],
        attrs
      )
    )

    socket
  end

  @impl true
  def update(%{action: :open} = assigns, socket) do
    party_type = assigns.party_type
    default_name = String.trim(assigns[:default_name] || "")

    {:ok,
     socket
     |> assign(:tenant, assigns.tenant)
     |> assign(:actor, assigns[:actor])
     |> assign(:show, true)
     |> assign(:party_type, party_type)
     |> assign(:context, assigns[:context] || %{})
     |> assign(:form, initial_form_data(party_type, default_name))
     |> assign(:submitting, false)
     |> assign(:error_message, nil)
     |> assign(:initialized, true)}
  end

  def update(assigns, socket) do
    socket =
      socket
      |> assign(:tenant, assigns[:tenant] || socket.assigns[:tenant])
      |> assign(:actor, assigns[:actor] || socket.assigns[:actor])

    socket =
      if socket.assigns[:initialized] do
        socket
      else
        socket
        |> assign(:show, false)
        |> assign(:party_type, :customer)
        |> assign(:context, %{})
        |> assign(:form, initial_form_data(:customer, ""))
        |> assign(:submitting, false)
        |> assign(:error_message, nil)
        |> assign(:initialized, true)
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("close_party_creator", _params, socket) do
    {:noreply, close(socket)}
  end

  def handle_event("update_party_form", params, socket) do
    {:noreply,
     socket
     |> assign(:form, Map.merge(socket.assigns.form, params))
     |> assign(:error_message, nil)}
  end

  def handle_event("create_party", params, socket) do
    form = Map.merge(socket.assigns.form, params)
    socket = socket |> assign(:form, form) |> assign(:submitting, true)
    name = String.trim(form["name"] || "")
    party_type = effective_party_type(socket.assigns.party_type, form)

    if name == "" do
      {:noreply,
       socket
       |> assign(:submitting, false)
       |> assign(:error_message, "#{party_label(party_type)} name is required")}
    else
      case create_party(
             party_type,
             form,
             socket.assigns.tenant,
             socket.assigns[:actor]
           ) do
        {:ok, party} ->
          send(
            self(),
            {:party_created,
             %{
               party: party,
               party_type: party_type,
               type: Atom.to_string(party_type),
               context: socket.assigns.context
             }}
          )

          send(self(), {:put_flash, :success, "#{party_label(party_type)} created"})

          {:noreply, close(socket)}

        {:error, reason} ->
          {:noreply,
           socket
           |> assign(:submitting, false)
           |> assign(
             :error_message,
             "Failed to create #{party_name(party_type)}: #{format_error(reason)}"
           )}
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <%= if @show do %>
        <SlideOutPanel.slide_out_panel
          id="global-party-creator-pane"
          title={"Add #{party_label(effective_party_type(@party_type, @form))}"}
          on_close="close_party_creator"
          phx_target={@myself}
          size="md"
          z_index="90"
        >
          <form
            id="party-creator-form"
            phx-change="update_party_form"
            phx-submit="create_party"
            phx-target={@myself}
            class="p-6 space-y-4"
          >
          <%= if @error_message do %>
            <div class="rounded-lg border border-error/30 bg-error/10 px-4 py-3 text-sm text-error">
              {@error_message}
            </div>
          <% end %>

          <%= if @party_type == :party do %>
            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-2">
                Type
              </label>
              <div class="flex items-center gap-4">
                <label class="inline-flex items-center gap-2 text-sm text-base-content">
                  <input
                    type="radio"
                    name="party_type"
                    value="vendor"
                    checked={effective_party_type(@party_type, @form) == :vendor}
                    class="radio radio-sm"
                  />
                  <span>Vendor</span>
                </label>
                <label class="inline-flex items-center gap-2 text-sm text-base-content">
                  <input
                    type="radio"
                    name="party_type"
                    value="customer"
                    checked={effective_party_type(@party_type, @form) == :customer}
                    class="radio radio-sm"
                  />
                  <span>Customer</span>
                </label>
              </div>
            </div>
          <% end %>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">
              Name <span class="text-error">*</span>
            </label>
            <input
              type="text"
              name="name"
              value={@form["name"]}
              placeholder={"#{party_label(effective_party_type(@party_type, @form))} name"}
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              required
              autofocus
            />
          </div>

          <%= if effective_party_type(@party_type, @form) == :customer do %>
            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Company Name
              </label>
              <input
                type="text"
                name="company_name"
                value={@form["company_name"]}
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>
          <% end %>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">
              Email
            </label>
            <input
              type="email"
              name="email"
              value={@form["email"]}
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>

          <div>
            <label class="block text-sm font-medium text-base-content/70 mb-1">
              Phone
            </label>
            <input
              type="tel"
              name="phone"
              value={@form["phone"]}
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
            />
          </div>

          <%= if effective_party_type(@party_type, @form) == :customer do %>
            <div class="pt-2">
              <h3 class="text-sm font-medium text-base-content mb-3">Billing Address</h3>
              <div class="space-y-3">
                <input
                  type="text"
                  name="billing_line1"
                  value={@form["billing_line1"]}
                  placeholder="Street Address"
                  class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                />
                <div class="grid grid-cols-2 gap-3">
                  <input
                    type="text"
                    name="billing_city"
                    value={@form["billing_city"]}
                    placeholder="City"
                    class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                  />
                  <input
                    type="text"
                    name="billing_state"
                    value={@form["billing_state"]}
                    placeholder="State"
                    class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                  />
                </div>
                <div class="grid grid-cols-2 gap-3">
                  <input
                    type="text"
                    name="billing_postal_code"
                    value={@form["billing_postal_code"]}
                    placeholder="Postal Code"
                    class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                  />
                  <input
                    type="text"
                    name="billing_country"
                    value={@form["billing_country"]}
                    placeholder="Country"
                    class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                  />
                </div>
              </div>
            </div>
          <% end %>
          </form>

          <:footer>
            <button
              type="button"
              phx-click="close_party_creator"
              phx-target={@myself}
              class="px-4 py-2 text-sm font-medium rounded-full bg-base-300 hover:bg-base-200 transition"
            >
              Cancel
            </button>
            <button
              type="submit"
              form="party-creator-form"
              disabled={@submitting}
              class="px-4 py-2 text-sm font-medium rounded-full bg-primary text-primary-content hover:bg-primary/90 transition disabled:opacity-50"
            >
              {if @submitting,
                do: "Creating...",
                else: "Create #{party_label(effective_party_type(@party_type, @form))}"}
            </button>
          </:footer>
        </SlideOutPanel.slide_out_panel>
      <% end %>
    </div>
    """
  end

  defp close(socket) do
    socket
    |> assign(:show, false)
    |> assign(:submitting, false)
    |> assign(:error_message, nil)
  end

  defp initial_form_data(:customer, name) do
    %{
      "name" => name,
      "company_name" => "",
      "email" => "",
      "phone" => "",
      "billing_line1" => "",
      "billing_city" => "",
      "billing_state" => "",
      "billing_postal_code" => "",
      "billing_country" => ""
    }
  end

  defp initial_form_data(:vendor, name) do
    %{
      "name" => name,
      "email" => "",
      "phone" => ""
    }
  end

  defp initial_form_data(:party, name) do
    :vendor
    |> initial_form_data(name)
    |> Map.put("party_type", "vendor")
  end

  defp create_party(:customer, form, tenant, actor) do
    canonical = %{
      "source_system" => "manual",
      "source_id" => "manual-#{System.unique_integer([:positive])}",
      "name" => form["name"],
      "company_name" => present(form["company_name"]),
      "email" => present(form["email"]),
      "phone" => present(form["phone"]),
      "billing_address" => build_billing_address(form)
    }

    Finance.create_canonical_customer(
      %{tenant_id: tenant.id, canonical: canonical},
      tenant: tenant.id,
      actor: actor
    )
  end

  defp create_party(:vendor, form, tenant, actor) do
    Ledger.create_canonical_vendor(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "manual-#{System.unique_integer([:positive])}",
        name: form["name"],
        email: present(form["email"]),
        phone: present(form["phone"])
      },
      tenant: tenant.id,
      actor: actor
    )
  end

  defp build_billing_address(form) do
    %{
      "line1" => present(form["billing_line1"]),
      "city" => present(form["billing_city"]),
      "state" => present(form["billing_state"]),
      "postal_code" => present(form["billing_postal_code"]),
      "country" => present(form["billing_country"])
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
    |> case do
      empty when empty == %{} -> nil
      address -> address
    end
  end

  defp present(nil), do: nil

  defp present(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp present(value), do: value

  defp format_error(%Ash.Error.Invalid{} = error), do: Exception.message(error)
  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)

  defp party_label(:customer), do: "Customer"
  defp party_label(:vendor), do: "Vendor"
  defp party_label(:party), do: "Party"
  defp party_name(:customer), do: "customer"
  defp party_name(:vendor), do: "vendor"
  defp party_name(:party), do: "party"

  defp effective_party_type(:party, %{"party_type" => "customer"}), do: :customer
  defp effective_party_type(:party, _form), do: :vendor
  defp effective_party_type(party_type, _form), do: party_type
end
