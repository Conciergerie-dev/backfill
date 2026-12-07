# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.GeneralTab do
  use BackfillWeb, :live_component

  alias Backfill.Tenants

  import BackfillWeb.CoreComponents, only: [styled_select: 1]
  import BackfillWeb.SettingsLive, only: [settings_card: 1]

  @countries [
    {"US", "United States"},
    {"CA", "Canada"},
    {"GB", "United Kingdom"},
    {"AU", "Australia"},
    {"DE", "Germany"},
    {"FR", "France"},
    {"ES", "Spain"},
    {"IT", "Italy"},
    {"NL", "Netherlands"},
    {"SE", "Sweden"},
    {"NO", "Norway"},
    {"DK", "Denmark"},
    {"FI", "Finland"},
    {"IE", "Ireland"},
    {"NZ", "New Zealand"},
    {"JP", "Japan"},
    {"SG", "Singapore"},
    {"HK", "Hong Kong"},
    {"MX", "Mexico"},
    {"BR", "Brazil"},
    {"IN", "India"},
    {"CH", "Switzerland"},
    {"AT", "Austria"},
    {"BE", "Belgium"},
    {"PT", "Portugal"},
    {"PL", "Poland"},
    {"CZ", "Czech Republic"}
  ]
  @timezones [
    {"Eastern Time", "America/New_York"},
    {"Central Time", "America/Chicago"},
    {"Mountain Time", "America/Denver"},
    {"Pacific Time", "America/Los_Angeles"},
    {"Arizona", "America/Phoenix"},
    {"Alaska", "America/Anchorage"},
    {"Hawaii", "Pacific/Honolulu"},
    {"UTC", "UTC"}
  ]

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(:tenant, assigns.tenant)
     |> assign(:actor, assigns[:actor])}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.settings_card
        title="Company Information"
        description="Basic company details and identification."
      >
        <.form for={%{}} as={:tenant} phx-submit="update_tenant" phx-target={@myself} class="space-y-4">
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Name</label>
            <input
              type="text"
              name="tenant[name]"
              value={@tenant.name}
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
            />
          </div>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Changes
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card title="Company Contact" description="Contact information for your business.">
        <.form for={%{}} as={:contact} phx-submit="update_contact" phx-target={@myself} class="space-y-4">
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Email</label>
              <input
                type="email"
                name="contact[email]"
                value={@tenant.email}
                placeholder="contact@company.com"
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Phone</label>
              <input
                type="tel"
                name="contact[phone]"
                value={@tenant.phone}
                placeholder="+1 (555) 123-4567"
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Website</label>
            <input
              type="url"
              name="contact[website]"
              value={@tenant.website}
              placeholder="https://www.company.com"
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
            />
          </div>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Contact Info
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card
        title="Digest Settings"
        description="Tenant-level schedule and delivery controls for summary emails."
      >
        <.form
          for={to_form(%{}, as: :digest)}
          id="digest-settings-form"
          phx-submit="update_digest_settings"
          phx-target={@myself}
          class="space-y-4"
        >
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Timezone</label>
            <.styled_select
              name="digest[timezone]"
              value={current_timezone(@tenant)}
              options={timezone_options()}
            />
          </div>

          <div class="space-y-3">
            <label class="flex items-center gap-3 cursor-pointer">
              <input type="hidden" name="digest[daily_enabled]" value="false" />
              <input
                id="digest-daily-enabled"
                type="checkbox"
                name="digest[daily_enabled]"
                value="true"
                checked={digest_enabled?(@tenant, "daily_enabled")}
                class="checkbox checkbox-primary checkbox-sm"
              />
              <span class="text-sm text-base-content">Send daily needs-attention digest</span>
            </label>

            <label class="flex items-center gap-3 cursor-pointer">
              <input type="hidden" name="digest[weekly_enabled]" value="false" />
              <input
                id="digest-weekly-enabled"
                type="checkbox"
                name="digest[weekly_enabled]"
                value="true"
                checked={digest_enabled?(@tenant, "weekly_enabled")}
                class="checkbox checkbox-primary checkbox-sm"
              />
              <span class="text-sm text-base-content">Send weekly financial summary</span>
            </label>
          </div>

          <div class="pt-2">
            <button
              id="save-digest-settings"
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Digest Settings
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card title="Business Address" description="Primary business location.">
        <.form for={%{}} as={:address} phx-submit="update_address" phx-target={@myself} class="space-y-4">
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Street Address</label>
            <input
              type="text"
              name="address[street]"
              value={
                get_in(@tenant.address || %{}, [:street]) ||
                  get_in(@tenant.address || %{}, ["street"])
              }
              placeholder="123 Main Street"
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
            />
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">
              Street Address Line 2
            </label>
            <input
              type="text"
              name="address[street2]"
              value={
                get_in(@tenant.address || %{}, [:street2]) ||
                  get_in(@tenant.address || %{}, ["street2"])
              }
              placeholder="Suite 100"
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
            />
          </div>
          <div class="grid grid-cols-4 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">City</label>
              <input
                type="text"
                name="address[city]"
                value={
                  get_in(@tenant.address || %{}, [:city]) || get_in(@tenant.address || %{}, ["city"])
                }
                placeholder="San Francisco"
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">State</label>
              <input
                type="text"
                name="address[state]"
                value={
                  get_in(@tenant.address || %{}, [:state]) ||
                    get_in(@tenant.address || %{}, ["state"])
                }
                placeholder="CA"
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Postal Code</label>
              <input
                type="text"
                name="address[postal_code]"
                value={
                  get_in(@tenant.address || %{}, [:postal_code]) ||
                    get_in(@tenant.address || %{}, ["postal_code"])
                }
                placeholder="94105"
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Country</label>
              <% current_country =
                get_in(@tenant.address || %{}, [:country]) ||
                  get_in(@tenant.address || %{}, ["country"]) || "US" %>
              <.styled_select
                name="address[country]"
                value={current_country}
                options={Enum.map(country_options(), fn {code, name} -> {name, code} end)}
              />
            </div>
          </div>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Address
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card
        title="Legal Information"
        description="Registered business name and tax identification."
      >
        <.form
          for={%{}}
          as={:legal}
          phx-submit="update_legal"
          phx-change="validate_legal"
          phx-target={@myself}
          class="space-y-4"
        >
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">
              Legal Business Name
            </label>
            <input
              type="text"
              name="legal[legal_name]"
              value={@tenant.legal_name}
              placeholder="Company, Inc."
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
            />
            <p class="text-xs text-base-content/50 mt-1">
              Official registered business name as it appears on tax documents
            </p>
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Tax ID / EIN</label>
            <input
              type="text"
              name="legal[tax_id]"
              value={mask_tax_id(@tenant.encrypted_tax_id)}
              placeholder="XX-XXXXXXX"
              class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary font-mono"
            />
            <p class="text-xs text-base-content/50 mt-1">
              Employer Identification Number (EIN) - encrypted at rest
            </p>
          </div>

          <div class="border-t border-neutral pt-4 mt-4">
            <label class="flex items-center gap-2 cursor-pointer">
              <input type="hidden" name="legal[legal_address_same_as_business]" value="false" />
              <input
                type="checkbox"
                name="legal[legal_address_same_as_business]"
                value="true"
                checked={@tenant.legal_address_same_as_business != false}
                phx-click="toggle_legal_address"
                phx-target={@myself}
                class="checkbox checkbox-primary checkbox-sm"
              />
              <span class="text-sm text-base-content">
                Legal address is the same as business address
              </span>
            </label>
          </div>

          <%= if @tenant.legal_address_same_as_business == false do %>
            <div class="space-y-4 p-4 bg-base-200/50 rounded-lg">
              <h4 class="text-sm font-medium text-base-content">Legal Address</h4>
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">Street Address</label>
                <input
                  type="text"
                  name="legal[legal_address][street]"
                  value={
                    get_in(@tenant.legal_address || %{}, [:street]) ||
                      get_in(@tenant.legal_address || %{}, ["street"])
                  }
                  placeholder="123 Main Street"
                  class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
                />
              </div>
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">
                  Street Address Line 2
                </label>
                <input
                  type="text"
                  name="legal[legal_address][street2]"
                  value={
                    get_in(@tenant.legal_address || %{}, [:street2]) ||
                      get_in(@tenant.legal_address || %{}, ["street2"])
                  }
                  placeholder="Suite 100"
                  class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
                />
              </div>
              <div class="grid grid-cols-4 gap-4">
                <div>
                  <label class="block text-sm font-medium text-base-content mb-1">City</label>
                  <input
                    type="text"
                    name="legal[legal_address][city]"
                    value={
                      get_in(@tenant.legal_address || %{}, [:city]) ||
                        get_in(@tenant.legal_address || %{}, ["city"])
                    }
                    placeholder="San Francisco"
                    class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
                  />
                </div>
                <div>
                  <label class="block text-sm font-medium text-base-content mb-1">State</label>
                  <input
                    type="text"
                    name="legal[legal_address][state]"
                    value={
                      get_in(@tenant.legal_address || %{}, [:state]) ||
                        get_in(@tenant.legal_address || %{}, ["state"])
                    }
                    placeholder="CA"
                    class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
                  />
                </div>
                <div>
                  <label class="block text-sm font-medium text-base-content mb-1">Postal Code</label>
                  <input
                    type="text"
                    name="legal[legal_address][postal_code]"
                    value={
                      get_in(@tenant.legal_address || %{}, [:postal_code]) ||
                        get_in(@tenant.legal_address || %{}, ["postal_code"])
                    }
                    placeholder="94105"
                    class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
                  />
                </div>
                <div>
                  <label class="block text-sm font-medium text-base-content mb-1">Country</label>
                  <% current_legal_country =
                    get_in(@tenant.legal_address || %{}, [:country]) ||
                      get_in(@tenant.legal_address || %{}, ["country"]) || "US" %>
                  <.styled_select
                    name="legal[legal_address][country]"
                    value={current_legal_country}
                    options={Enum.map(country_options(), fn {code, name} -> {name, code} end)}
                  />
                </div>
              </div>
            </div>
          <% end %>

          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Legal Info
            </button>
          </div>
        </.form>
      </.settings_card>
    </div>
    """
  end

  # ========================================
  # Event Handlers
  # ========================================

  @impl true
  def handle_event("update_tenant", %{"tenant" => params}, socket) do
    tenant = socket.assigns.tenant

    case Tenants.update_tenant(tenant, params, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated company settings",
          metadata: %{changes: diff_changes(tenant, params)},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Company settings updated successfully")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update company settings")}
    end
  end

  def handle_event("update_contact", %{"contact" => params}, socket) do
    tenant = socket.assigns.tenant

    update_params = %{
      email: params["email"],
      phone: params["phone"],
      website: params["website"]
    }

    case Tenants.update_tenant(tenant, update_params, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.contact_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated company contact information",
          metadata: %{changes: diff_changes(tenant, update_params)},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Contact information updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update contact information")}
    end
  end

  def handle_event("update_address", %{"address" => params}, socket) do
    tenant = socket.assigns.tenant

    address = %{
      street: params["street"],
      street2: params["street2"],
      city: params["city"],
      state: params["state"],
      postal_code: params["postal_code"],
      country: params["country"] || "US"
    }

    case Tenants.update_tenant(tenant, %{address: address}, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.address_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated business address",
          metadata: %{changes: diff_changes(tenant, %{address: address})},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Business address updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update business address")}
    end
  end

  def handle_event("update_digest_settings", %{"digest" => params}, socket) do
    tenant = socket.assigns.tenant
    timezone = normalize_timezone(params["timezone"])

    digest_settings = %{
      "daily_enabled" => params["daily_enabled"] == "true",
      "weekly_enabled" => params["weekly_enabled"] == "true"
    }

    update_params = %{timezone: timezone, digest_settings: digest_settings}

    case Tenants.update_tenant(tenant, update_params, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.digest_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated digest settings",
          metadata: %{changes: diff_changes(tenant, update_params)},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Digest settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update digest settings")}
    end
  end

  def handle_event("update_legal", %{"legal" => params}, socket) do
    tenant = socket.assigns.tenant

    update_params = %{
      legal_name: params["legal_name"],
      legal_address_same_as_business: params["legal_address_same_as_business"] == "true"
    }

    # Only update tax_id if it's not a masked value (contains asterisks) or empty
    update_params =
      case params["tax_id"] do
        nil ->
          update_params

        "" ->
          update_params

        tax_id when is_binary(tax_id) ->
          if String.contains?(tax_id, "*") do
            update_params
          else
            Map.put(update_params, :encrypted_tax_id, tax_id)
          end
      end

    # Add legal address if different from business
    update_params =
      if params["legal_address_same_as_business"] != "true" && params["legal_address"] do
        la = params["legal_address"]

        legal_address = %{
          street: la["street"],
          street2: la["street2"],
          city: la["city"],
          state: la["state"],
          postal_code: la["postal_code"],
          country: la["country"] || "US"
        }

        Map.put(update_params, :legal_address, legal_address)
      else
        update_params
      end

    case Tenants.update_tenant(tenant, update_params, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        # Log changes but redact tax_id for security
        safe_changes =
          update_params
          |> Map.delete(:encrypted_tax_id)
          |> Map.put(:tax_id_changed, Map.has_key?(update_params, :encrypted_tax_id))

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.legal_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated legal information",
          metadata: %{changes: diff_changes(tenant, safe_changes)},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Legal information updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update legal information")}
    end
  end

  def handle_event("validate_legal", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("toggle_legal_address", _params, socket) do
    tenant = socket.assigns.tenant
    new_value = not (tenant.legal_address_same_as_business || true)

    case Tenants.update_tenant(
           tenant,
           %{legal_address_same_as_business: new_value},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})
        {:noreply, assign(socket, :tenant, updated_tenant)}

      {:error, _changeset} ->
        {:noreply, socket}
    end
  end

  # ========================================
  # Private Helpers
  # ========================================

  defp notify_flash(socket, kind, msg) do
    send(self(), {:put_flash, kind, msg})
    socket
  end

  defp diff_changes(old_record, new_params) do
    Enum.reduce(new_params, %{}, fn {key, new_val}, acc ->
      atom_key = if is_binary(key), do: String.to_existing_atom(key), else: key
      old_val = Map.get(old_record, atom_key)
      new_str = to_diff_string(new_val)
      old_str = to_diff_string(old_val)

      if old_str == new_str do
        acc
      else
        Map.put(acc, key, %{from: old_str, to: new_str})
      end
    end)
  end

  defp to_diff_string(nil), do: nil
  defp to_diff_string(v) when is_binary(v), do: v
  defp to_diff_string(v) when is_atom(v), do: Atom.to_string(v)
  defp to_diff_string(v) when is_number(v), do: to_string(v)
  defp to_diff_string(v) when is_boolean(v), do: to_string(v)
  defp to_diff_string(v), do: inspect(v)

  defp actor_id(%{assigns: %{actor: %Backfill.Actor{user: %{id: id}}}}), do: id
  defp actor_id(_), do: nil

  defp actor_label(%{assigns: %{actor: %Backfill.Actor{user: user}}}),
    do: user.name || user.email

  defp actor_label(_), do: nil

  defp actor_ip(%{assigns: %{actor: %Backfill.Actor{ip_address: ip}}}), do: ip
  defp actor_ip(_), do: nil

  defp country_options, do: @countries

  defp timezone_options, do: @timezones

  defp current_timezone(tenant) do
    tenant.timezone || Backfill.NotificationDigests.default_timezone()
  end

  defp digest_enabled?(tenant, key) do
    settings = tenant.digest_settings || Backfill.NotificationDigests.default_settings()

    case Map.get(settings, key, true) do
      false -> false
      "false" -> false
      _ -> true
    end
  end

  defp normalize_timezone(timezone) when is_binary(timezone) do
    valid_timezones = Enum.map(@timezones, fn {_label, value} -> value end)

    if timezone in valid_timezones do
      timezone
    else
      Backfill.NotificationDigests.default_timezone()
    end
  end

  defp normalize_timezone(_), do: Backfill.NotificationDigests.default_timezone()

  defp mask_tax_id(nil), do: ""
  defp mask_tax_id(""), do: ""
  defp mask_tax_id(:error), do: ""

  defp mask_tax_id(tax_id) when is_binary(tax_id) do
    clean = String.replace(tax_id, ~r/[^a-zA-Z0-9]/, "")

    if String.length(clean) > 4 do
      last_four = String.slice(clean, -4, 4)
      "**-***#{last_four}"
    else
      tax_id
    end
  end
end
