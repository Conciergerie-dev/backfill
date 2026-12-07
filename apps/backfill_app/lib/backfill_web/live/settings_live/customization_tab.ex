# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.CustomizationTab do
  use BackfillWeb, :live_component

  alias Backfill.DashboardConfig
  alias Backfill.NavVisibility
  alias Backfill.Tenants
  import BackfillWeb.SettingsLive, only: [settings_card: 1]

  @impl true
  def update(assigns, socket) do
    tenant = assigns.tenant

    {:ok,
     socket
     |> assign(:tenant, tenant)
     |> assign(:actor, assigns[:actor])}
  end

  @impl true
  def render(assigns) do
    items = NavVisibility.hideable_items()
    assigns = assign(assigns, :hideable_items, items)

    ~H"""
    <div class="space-y-6">
      <.settings_card
        title="Navigation Visibility"
        description="Choose which sections appear in the sidebar. Hidden sections won't be accessible to any team member."
      >
        <form phx-submit="update_nav_visibility" phx-target={@myself} class="space-y-3">
          <div class="space-y-2">
            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3">Money In</p>
            <.visibility_toggle
              key="quotes"
              label="Quotes"
              description="Sales quotes and estimates for customers"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="sales_orders"
              label="Sales Orders"
              description="Committed customer orders awaiting fulfillment or invoicing"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="sales_receipts"
              label="Sales Receipts"
              description="Point-of-sale revenue transactions"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="credit_memos"
              label="Credit Memos"
              description="AR adjustments and customer credits"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="refund_receipts"
              label="Refund Receipts"
              description="Customer refund transactions"
              nav_visibility={@tenant.nav_visibility}
            />

            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3 pt-4">Money Out</p>
            <.visibility_toggle
              key="purchase_orders"
              label="Purchase Orders"
              description="Pre-purchase authorization documents"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="vendor_credits"
              label="Vendor Credits"
              description="AP adjustments and vendor refunds"
              nav_visibility={@tenant.nav_visibility}
            />

            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3 pt-4">Banking</p>
            <.visibility_toggle
              key="transfers"
              label="Transfers"
              description="Internal bank-to-bank transfers"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="deposits"
              label="Deposits"
              description="Bank deposit transactions"
              nav_visibility={@tenant.nav_visibility}
            />
            <.visibility_toggle
              key="payouts"
              label="Payouts"
              description="Outgoing payout transactions"
              nav_visibility={@tenant.nav_visibility}
            />

            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3 pt-4">Accounting</p>
            <.visibility_toggle
              key="dimensions"
              label="Dimensions"
              description="Classes, locations, and custom dimensions for transaction tagging"
              nav_visibility={@tenant.nav_visibility}
            />
          </div>
          <p class="text-xs text-base-content/40 mt-1">
            Hiding a section removes it from the sidebar and blocks direct URL access for all team members.
          </p>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Navigation Settings
            </button>
          </div>
        </form>
      </.settings_card>

      <.settings_card
        title="Dashboard"
        description="Choose which dashboard widgets appear and set their defaults. The KPI strip and the To Approve queue are always shown."
      >
        <form phx-submit="update_dashboard_config" phx-target={@myself} class="space-y-3">
          <div class="space-y-2">
            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3">
              Widgets
            </p>
            <.widget_toggle
              :for={{key, label} <- Enum.sort(DashboardConfig.hideable_widgets())}
              key={key}
              label={label}
              dashboard_config={@tenant.dashboard_config}
            />

            <p class="text-xs font-medium text-base-content/50 uppercase tracking-wider mb-3 pt-4">
              Defaults
            </p>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg">
              <div>
                <span class="text-sm font-medium text-base-content">Recent Activity tab</span>
                <p class="text-xs text-base-content/50">
                  Which tab the Recent Activity widget opens on
                </p>
              </div>
              <select name="settings[recent_activity_default_tab]" class="select select-sm">
                <option
                  :for={tab <- DashboardConfig.activity_tabs()}
                  value={tab}
                  selected={DashboardConfig.default_activity_tab(@tenant.dashboard_config) == tab}
                >
                  {String.capitalize(tab)}
                </option>
              </select>
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg">
              <div>
                <span class="text-sm font-medium text-base-content">Top Vendors window</span>
                <p class="text-xs text-base-content/50">Default spend window for Top Vendors</p>
              </div>
              <select name="settings[top_vendors_window]" class="select select-sm">
                <option
                  :for={window <- DashboardConfig.vendor_windows()}
                  value={window}
                  selected={DashboardConfig.default_vendor_window(@tenant.dashboard_config) == window}
                >
                  {vendor_window_label(window)}
                </option>
              </select>
            </label>
          </div>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Dashboard Settings
            </button>
          </div>
        </form>
      </.settings_card>
    </div>
    """
  end

  attr(:key, :string, required: true)
  attr(:label, :string, required: true)
  attr(:dashboard_config, :map, required: true)

  defp widget_toggle(assigns) do
    ~H"""
    <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
      <span class="text-sm font-medium text-base-content">{@label}</span>
      <input
        type="checkbox"
        name={"widgets[#{@key}]"}
        value="true"
        checked={DashboardConfig.visible?(@dashboard_config, @key)}
        class="toggle toggle-primary toggle-sm"
      />
    </label>
    """
  end

  defp vendor_window_label("30"), do: "30 days"
  defp vendor_window_label("90"), do: "90 days"
  defp vendor_window_label("ytd"), do: "Year to date"
  defp vendor_window_label(other), do: other

  attr(:key, :string, required: true)
  attr(:label, :string, required: true)
  attr(:description, :string, required: true)
  attr(:nav_visibility, :map, required: true)

  defp visibility_toggle(assigns) do
    ~H"""
    <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
      <div>
        <span class="text-sm font-medium text-base-content">{@label}</span>
        <p class="text-xs text-base-content/50">{@description}</p>
      </div>
      <input
        type="checkbox"
        name={"visibility[#{@key}]"}
        value="true"
        checked={NavVisibility.visible?(@nav_visibility, @key)}
        class="toggle toggle-primary toggle-sm"
      />
    </label>
    """
  end

  @impl true
  def handle_event("update_nav_visibility", params, socket) do
    tenant = socket.assigns.tenant
    visibility_params = params["visibility"] || %{}

    # Build nav_visibility map: only store keys that are hidden (false)
    # Unchecked checkboxes are absent from params
    nav_visibility =
      for {key, _label} <- NavVisibility.hideable_items(), into: %{} do
        if visibility_params[key] == "true" do
          {key, true}
        else
          {key, false}
        end
      end
      |> Map.reject(fn {_k, v} -> v == true end)

    case Tenants.update_tenant(
           tenant,
           %{nav_visibility: nav_visibility},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.nav_visibility_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated navigation visibility settings",
          metadata: %{nav_visibility: nav_visibility},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Navigation settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update navigation settings")}
    end
  end

  def handle_event("update_dashboard_config", params, socket) do
    tenant = socket.assigns.tenant
    widget_params = params["widgets"] || %{}
    settings = params["settings"] || %{}

    # Only store non-defaults: `key => false` for hidden widgets, scalar
    # settings only when they differ from the default.
    hidden =
      for {key, _label} <- DashboardConfig.hideable_widgets(),
          widget_params[key] != "true",
          into: %{} do
        {key, false}
      end

    dashboard_config =
      hidden
      |> put_non_default(
        "recent_activity_default_tab",
        settings["recent_activity_default_tab"],
        DashboardConfig.default_activity_tab(%{})
      )
      |> put_non_default(
        "top_vendors_window",
        settings["top_vendors_window"],
        DashboardConfig.default_vendor_window(%{})
      )

    case Tenants.update_tenant(
           tenant,
           %{dashboard_config: dashboard_config},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.dashboard_config_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated dashboard settings",
          metadata: %{dashboard_config: dashboard_config},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Dashboard settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update dashboard settings")}
    end
  end

  defp put_non_default(config, _key, nil, _default), do: config
  defp put_non_default(config, _key, value, default) when value == default, do: config
  defp put_non_default(config, key, value, _default), do: Map.put(config, key, value)

  defp notify_flash(socket, kind, msg) do
    send(self(), {:put_flash, kind, msg})
    socket
  end

  defp actor_id(%{assigns: %{actor: %Backfill.Actor{user: %{id: id}}}}), do: id
  defp actor_id(_), do: nil

  defp actor_label(%{assigns: %{actor: %Backfill.Actor{user: user}}}),
    do: user.name || user.email

  defp actor_label(_), do: nil

  defp actor_ip(%{assigns: %{actor: %Backfill.Actor{ip_address: ip}}}), do: ip
  defp actor_ip(_), do: nil
end
