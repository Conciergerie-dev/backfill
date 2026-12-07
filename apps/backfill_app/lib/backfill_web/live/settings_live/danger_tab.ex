# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.DangerTab do
  use BackfillWeb, :live_component

  alias Ash.Query
  require Ash.Query
  alias Backfill.Accounts
  alias Backfill.Quarantine
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.TenantContext
  alias Backfill.Tenants

  import BackfillWeb.SettingsLive, only: [settings_card: 1]

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, :tenant, assigns.tenant)
    socket = assign(socket, :current_user, assigns.current_user)
    socket = assign(socket, :actor, assigns[:actor])

    socket =
      if connected?(socket) && !socket.assigns[:loaded] do
        socket
        |> load_danger_data()
        |> assign(:loaded, true)
      else
        socket
        |> assign_new(:quarantine_count, fn -> 0 end)
        |> assign_new(:user_tenant_count, fn -> 0 end)
        |> assign_new(:delete_company_confirmation, fn -> false end)
        |> assign_new(:deleting, fn -> false end)
        |> assign_new(:loaded, fn -> false end)
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="bg-error/5 border border-error/20 rounded-lg p-4">
        <div class="flex items-start gap-3">
          <svg class="w-5 h-5 text-error mt-0.5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
            <path
              stroke-linecap="round"
              stroke-linejoin="round"
              stroke-width="2"
              d="M12 9v2m0 4h.01m-6.938 4h13.856c1.54 0 2.502-1.667 1.732-3L13.732 4c-.77-1.333-2.694-1.333-3.464 0L3.34 16c-.77 1.333.192 3 1.732 3z"
            />
          </svg>
          <div>
            <h3 class="font-medium text-error">Danger Zone</h3>
            <p class="text-sm text-base-content/60 mt-1">
              Actions here can affect system operation. Proceed with caution.
            </p>
          </div>
        </div>
      </div>

      <.settings_card
        title="Clear Quarantine"
        description="Resolve all quarantine records."
        variant={:danger}
      >
        <div class="flex items-center justify-between">
          <div>
            <p class="text-sm text-base-content">
              <span class="font-semibold">{@quarantine_count}</span> records in quarantine
            </p>
            <p class="text-xs text-base-content/50 mt-1">
              This will mark all open quarantine records as resolved.
            </p>
          </div>
          <button
            phx-click="clear_quarantine"
            phx-target={@myself}
            data-confirm={"Resolve #{@quarantine_count} open quarantine records? These documents will NOT be posted to your books, and this cannot be undone."}
            class="px-4 py-2 text-sm font-medium bg-error text-error-content rounded-full hover:bg-error/90 transition disabled:opacity-50 disabled:cursor-not-allowed"
            disabled={@quarantine_count == 0}
          >
            Clear All
          </button>
        </div>
      </.settings_card>

      <.settings_card
        title="Delete Company"
        description="Delete this company and its records, and schedule permanent removal of stored files."
        variant={:danger}
      >
        <div class="flex items-center justify-between">
          <div>
            <p class="text-sm text-base-content">
              Delete <span class="font-semibold">{@tenant.name}</span>
            </p>
            <%= if @user_tenant_count == 1 do %>
              <p class="text-xs text-base-content/50 mt-1">
                This is your only company.
                <.link navigate={~p"/account"} class="text-primary hover:underline">
                  Delete your account instead
                </.link>
                to remove it.
              </p>
            <% else %>
              <p class="text-xs text-base-content/50 mt-1">
                This action is irreversible. Company access ends immediately; stored file cleanup runs in the background.
              </p>
            <% end %>
          </div>
          <%= if @user_tenant_count == 1 do %>
            <button
              disabled
              class="px-4 py-2 text-sm font-medium bg-base-300 text-base-content/50 rounded-full cursor-not-allowed"
            >
              Delete Company
            </button>
          <% else %>
            <button
              phx-click="open_delete_company_modal"
              phx-target={@myself}
              class="px-4 py-2 text-sm font-medium bg-error text-error-content rounded-full hover:bg-error/90 transition"
            >
              Delete Company
            </button>
          <% end %>
        </div>
      </.settings_card>

      <%!-- Delete Company Confirmation Modal --%>
      <%= if @delete_company_confirmation do %>
        <div
          class="fixed inset-0 z-50 overflow-y-auto"
          aria-labelledby="modal-title"
          role="dialog"
          aria-modal="true"
        >
          <div class="flex min-h-full items-end justify-center p-4 text-center sm:items-center sm:p-0">
            <div
              class="fixed inset-0 bg-base-content/50"
              phx-click="close_delete_company_modal"
              phx-target={@myself}
            >
            </div>
            <div class="relative overflow-hidden rounded-lg bg-base-100 text-left shadow-xl sm:my-8 sm:w-full sm:max-w-lg">
              <div class="p-6">
                <div class="flex items-start gap-4">
                  <div class="flex h-10 w-10 items-center justify-center rounded-full bg-error/10 shrink-0">
                    <svg
                      class="w-5 h-5 text-error"
                      fill="none"
                      stroke="currentColor"
                      viewBox="0 0 24 24"
                    >
                      <path
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        stroke-width="2"
                        d="M12 9v2m0 4h.01m-6.938 4h13.856c1.54 0 2.502-1.667 1.732-3L13.732 4c-.77-1.333-2.694-1.333-3.464 0L3.34 16c-.77 1.333.192 3 1.732 3z"
                      />
                    </svg>
                  </div>
                  <div class="flex-1">
                    <h3 class="text-lg font-semibold text-base-content" id="modal-title">
                      Delete {@tenant.name}
                    </h3>
                    <p class="mt-2 text-sm text-base-content/70">
                      This action cannot be undone. It deletes the company's active records, including:
                    </p>
                    <ul class="mt-2 text-sm text-base-content/70 list-disc list-inside">
                      <li>All journal entries and transactions</li>
                      <li>Chart of accounts</li>
                      <li>Connections and credentials</li>
                      <li>Policies and configurations</li>
                      <li>Private assistant conversations and notifications</li>
                    </ul>
                    <p class="mt-2 text-sm text-base-content/70">
                      Downloads stop immediately. Stored files are removed in the background, with retries if storage is unavailable.
                      Operator-managed backups and external provider copies follow their own retention policies.
                    </p>
                    <.form
                      for={%{}}
                      as={:delete_company}
                      phx-submit="confirm_delete_company"
                      phx-target={@myself}
                      class="mt-4"
                    >
                      <label class="block text-sm font-medium text-base-content mb-1">
                        Type
                        <span class="font-mono bg-base-200 px-1.5 py-0.5 rounded">{@tenant.name}</span>
                        to confirm:
                      </label>
                      <input
                        type="text"
                        name="confirmation_name"
                        autocomplete="off"
                        class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-error"
                        placeholder="Company name"
                      />
                      <div class="mt-4 flex gap-3 justify-end">
                        <button
                          type="button"
                          phx-click="close_delete_company_modal"
                          phx-target={@myself}
                          class="px-4 py-2 text-sm font-medium text-base-content/70 hover:text-base-content hover:bg-base-200 rounded-full transition disabled:opacity-50 disabled:cursor-not-allowed"
                          disabled={@deleting}
                        >
                          Cancel
                        </button>
                        <button
                          type="submit"
                          class="px-4 py-2 text-sm font-medium bg-error text-error-content rounded-full hover:bg-error/90 transition disabled:opacity-50 disabled:cursor-not-allowed inline-flex items-center gap-2"
                          disabled={@deleting}
                        >
                          <%= if @deleting do %>
                            <span class="loading loading-spinner loading-xs"></span>
                            Deleting company...
                          <% else %>
                            Delete Company
                          <% end %>
                        </button>
                      </div>
                    </.form>
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # ========================================
  # Event Handlers
  # ========================================

  @impl true
  def handle_event("clear_quarantine", _, socket) do
    tenant_id = socket.assigns.tenant.id

    case Quarantine.resolve_all_open(tenant_id, "Bulk cleared from settings",
           actor: socket.assigns[:actor]
         ) do
      {:ok, count} ->
        {:noreply,
         socket
         |> assign(:quarantine_count, 0)
         |> notify_flash(:success, "Resolved #{count} quarantine records")}

      {:error, _reason} ->
        {:noreply, notify_flash(socket, :error, "Failed to clear quarantine records")}
    end
  end

  def handle_event("open_delete_company_modal", _, socket) do
    {:noreply, assign(socket, :delete_company_confirmation, true)}
  end

  def handle_event("close_delete_company_modal", _, socket) do
    {:noreply, assign(socket, :delete_company_confirmation, false)}
  end

  def handle_event("confirm_delete_company", %{"confirmation_name" => name}, socket) do
    tenant = socket.assigns.tenant
    current_user = socket.assigns.current_user

    if String.trim(name) == tenant.name do
      socket = assign(socket, :deleting, true)

      # Delete the tenant
      case Tenants.delete_tenant(tenant) do
        {:ok, _} ->
          # Find another company to redirect to
          {:ok, tenant_users} = Accounts.list_tenant_users_for_user(current_user.id)
          remaining_tenant = Enum.find(tenant_users, fn tu -> tu.tenant_id != tenant.id end)

          if remaining_tenant do
            token =
              BackfillWeb.CompanySwitchController.sign_switch_token(remaining_tenant.tenant_id)

            {:noreply,
             socket
             |> put_flash(:success, "Company deleted successfully")
             |> redirect(to: ~p"/companies/switch/#{remaining_tenant.tenant_id}?token=#{token}")}
          else
            # No remaining companies - this shouldn't happen due to UI guards, but handle gracefully
            {:noreply,
             socket
             |> put_flash(:success, "Company deleted successfully")
             |> redirect(to: ~p"/log-in")}
          end

        {:error, reason} ->
          require Logger
          Logger.error("Failed to delete tenant #{tenant.id}: #{inspect(reason)}")

          {:noreply,
           socket
           |> assign(:delete_company_confirmation, false)
           |> assign(:deleting, false)
           |> notify_flash(:error, "Failed to delete company")}
      end
    else
      {:noreply,
       notify_flash(socket, :error, "Company name doesn't match. Please type the exact name.")}
    end
  end

  # ========================================
  # Private Helpers
  # ========================================

  defp notify_flash(socket, kind, msg) do
    send(self(), {:put_flash, kind, msg})
    socket
  end

  defp load_danger_data(socket) do
    tenant = socket.assigns.tenant
    current_user = socket.assigns.current_user

    quarantine_count =
      if tenant do
        QuarantineRecord
        |> Query.for_read(:read)
        |> Query.filter(status == :open)
        |> TenantContext.attach(tenant.id)
        |> Ash.count!()
      else
        0
      end

    user_tenant_count =
      if current_user do
        Accounts.count_tenants_for_user(current_user.id)
      else
        0
      end

    socket
    |> assign(:quarantine_count, quarantine_count)
    |> assign(:user_tenant_count, user_tenant_count)
    |> assign_new(:delete_company_confirmation, fn -> false end)
    |> assign_new(:deleting, fn -> false end)
  end
end
