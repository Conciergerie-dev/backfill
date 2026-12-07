# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AccountSettingsLive do
  @moduledoc """
  LiveView for user account settings.

  Allows users to manage their personal profile settings (name, etc.)
  and security settings (TOTP MFA).
  """
  use BackfillWeb, :live_view

  alias Backfill.Accounts
  alias Backfill.Accounts.TOTP
  alias Backfill.NotificationPreferences
  alias BackfillWeb.Plugs.RateLimit

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    changeset = Accounts.change_user_profile(user)

    tenant_count = Accounts.count_tenants_for_user(user.id)
    tenant_options = tenant_options(socket.assigns[:user_tenants] || [])
    tenant_user = socket.assigns[:current_tenant_user]

    notification_preferences =
      NotificationPreferences.visible_preferences(tenant_user && tenant_user.role)

    socket =
      socket
      |> assign(:page_title, "Account Settings")
      |> assign(:toolbar_width, :contained)
      |> assign(:form, to_form(changeset))
      |> assign(:tenant_options, tenant_options)
      # TOTP MFA state
      |> assign(:totp_enabled, user.totp_enabled || false)
      |> assign(:totp_setup_mode, false)
      |> assign(:totp_secret, nil)
      |> assign(:totp_error, nil)
      |> assign(:totp_verify_form, to_form(%{"code" => ""}))
      # Notification preferences
      |> assign(:notification_preferences, notification_preferences)
      # Account deletion state
      |> assign(:tenant_count, tenant_count)
      |> assign(:delete_account_confirmation, false)
      |> maybe_load_notification_preferences()

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-7xl mx-auto px-4 py-8">
      <div class="mb-8">
        <h1 class="text-2xl font-bold text-base-content">Account Settings</h1>
        <p class="mt-1 text-base-content/70">Manage your personal profile and security settings</p>
      </div>

      <%!-- Profile Section --%>
      <div class="bg-base-100 rounded-lg border border-neutral shadow-sm">
        <div class="p-6 border-b border-neutral">
          <h2 class="text-lg font-semibold text-base-content">Profile</h2>
          <p class="mt-1 text-sm text-base-content/70">Your personal information</p>
        </div>

        <.form for={@form} phx-submit="save" phx-change="validate" class="p-6 space-y-6">
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label for="first_name" class="block text-sm font-medium text-base-content">
                First Name <span class="text-error">*</span>
              </label>
              <input
                type="text"
                id="first_name"
                name="user[first_name]"
                value={@form[:first_name].value}
                placeholder="First name"
                class="mt-1 block w-full rounded-lg border border-neutral px-4 py-2.5 shadow-sm focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary"
              />
              <p :for={{msg, _opts} <- @form[:first_name].errors} class="mt-1 text-sm text-error">
                {msg}
              </p>
            </div>

            <div>
              <label for="last_name" class="block text-sm font-medium text-base-content">
                Last Name <span class="text-error">*</span>
              </label>
              <input
                type="text"
                id="last_name"
                name="user[last_name]"
                value={@form[:last_name].value}
                placeholder="Last name"
                class="mt-1 block w-full rounded-lg border border-neutral px-4 py-2.5 shadow-sm focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary"
              />
              <p :for={{msg, _opts} <- @form[:last_name].errors} class="mt-1 text-sm text-error">
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label for="phone" class="block text-sm font-medium text-base-content">
              Phone
            </label>
            <input
              type="tel"
              id="phone"
              name="user[phone]"
              value={@form[:phone].value}
              placeholder="+1 (555) 123-4567"
              class="mt-1 block w-full rounded-lg border border-neutral px-4 py-2.5 shadow-sm focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary"
            />
            <p :for={{msg, _opts} <- @form[:phone].errors} class="mt-1 text-sm text-error">
              {msg}
            </p>
          </div>

          <div>
            <label class="block text-sm font-medium text-base-content">
              Email
            </label>
            <p class="mt-1 text-base-content">{@current_user.email}</p>
            <p class="mt-1 text-xs text-base-content/60">
              Email is managed through your organization's authentication settings
            </p>
          </div>

          <div>
            <label for="default_tenant_id" class="block text-sm font-medium text-base-content">
              Default Company
            </label>
            <%= if length(@tenant_options) > 1 do %>
              <.styled_select
                id="default_tenant_id"
                name="user[default_tenant_id]"
                value={@form[:default_tenant_id].value}
                options={@tenant_options}
                wrapper_class="mt-1"
                class="py-2.5"
              />
              <p class="mt-1 text-xs text-base-content/60">
                The first company you'll see after signing in to Backfill.
              </p>
            <% else %>
              <p class="mt-1 text-base-content">{@current_tenant.name}</p>
            <% end %>
            <p :for={{msg, _opts} <- @form[:default_tenant_id].errors} class="mt-1 text-sm text-error">
              {msg}
            </p>
          </div>
          <button
            type="submit"
            class="btn btn-primary"
          >
            Save Changes
          </button>
        </.form>
      </div>

      <%!-- Notifications Section --%>
      <div
        id="notification_preferences"
        class="mt-8 bg-base-100 rounded-lg border border-neutral shadow-sm"
      >
        <div class="p-6 border-b border-neutral">
          <h2 class="text-lg font-semibold text-base-content">Notifications</h2>
          <p class="mt-1 text-sm text-base-content/70">
            Choose which Backfill emails arrive in your inbox.
          </p>
        </div>

        <div class="divide-y divide-neutral">
          <div
            :for={preference <- @notification_preferences}
            id={"notification_preference_#{preference.category}"}
            class="p-6 flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between"
          >
            <div>
              <p class="font-medium text-base-content">{preference.label}</p>
              <p class="mt-1 text-sm text-base-content/60">{preference.description}</p>
            </div>

            <div class="flex items-center gap-3">
              <button
                type="button"
                id={"notification_pref_#{preference.category}"}
                phx-click="toggle_notification_preference"
                phx-value-category={preference.category}
                phx-value-enabled={to_string(!preference.email_enabled)}
                class={[
                  "relative inline-flex h-6 w-11 shrink-0 cursor-pointer rounded-full border-2 border-transparent transition-colors focus:outline-none focus:ring-2 focus:ring-primary focus:ring-offset-2",
                  preference.email_enabled && "bg-primary",
                  !preference.email_enabled && "bg-base-300"
                ]}
                aria-label={"Toggle #{preference.label}"}
                aria-pressed={preference.email_enabled}
              >
                <span
                  class={[
                    "pointer-events-none inline-block h-5 w-5 transform rounded-full bg-white shadow ring-0 transition",
                    preference.email_enabled && "translate-x-5",
                    !preference.email_enabled && "translate-x-0"
                  ]}
                >
                </span>
              </button>
            </div>
          </div>
        </div>
      </div>

      <section class="mt-8 rounded-lg border border-neutral p-6">
        <h2 class="text-lg font-semibold">Password and two-factor authentication</h2>
        <a href="/reset-password" class="link">Set or reset your password</a>
        <p :if={@totp_error} class="text-error mt-4">{@totp_error}</p>
        <%= cond do %>
          <% @totp_enabled -> %>
            <p class="mt-4">Two-factor authentication is enabled.</p>
            <.form for={@totp_verify_form} id="disable-totp-form" phx-submit="disable_totp" class="mt-4">
              <.input field={@totp_verify_form[:code]} label="Authenticator code" autocomplete="one-time-code" required />
              <button class="btn mt-2">Disable two-factor authentication</button>
            </.form>
          <% @totp_setup_mode -> %>
            <p class="mt-4">Enter this setup key in your authenticator app:</p>
            <code>{Base.encode32(@totp_secret, padding: false)}</code>
            <.form for={@totp_verify_form} id="enable-totp-form" phx-submit="verify_totp" class="mt-4">
              <.input field={@totp_verify_form[:code]} label="Authenticator code" autocomplete="one-time-code" required />
              <button class="btn mt-2">Enable two-factor authentication</button>
            </.form>
            <button phx-click="cancel_totp_setup" class="btn btn-ghost">Cancel</button>
          <% true -> %>
            <button phx-click="start_totp_setup" class="btn block mt-4">Set up two-factor authentication</button>
        <% end %>
      </section>

      <%!-- Danger Zone Section --%>
      <div class="mt-8 bg-base-100 rounded-lg border border-error/30 shadow-sm">
        <div class="p-6 border-b border-error/30">
          <h2 class="text-lg font-semibold text-error">Danger Zone</h2>
          <p class="mt-1 text-sm text-base-content/70">
            Permanent actions that cannot be undone
          </p>
        </div>

        <div class="p-6">
          <div class="flex items-center justify-between">
            <div>
              <p class="font-medium text-base-content">Delete Account</p>
              <p class="text-sm text-base-content/60 mt-1">
                Delete your profile, private chats, and sole-admin companies.
              </p>
              <p class="text-sm text-base-content/60 mt-1">
                This will delete <span class="font-semibold">{@tenant_count}</span>
                {if @tenant_count == 1, do: "company", else: "companies"} where you are the sole admin.
              </p>
            </div>
            <button
              type="button"
              phx-click="open_delete_account_modal"
              class="rounded-full bg-error px-4 py-2 text-sm font-medium text-white hover:bg-error/80 cursor-pointer"
            >
              Delete Account
            </button>
          </div>
        </div>
      </div>

      <%!-- Delete Account Confirmation Modal --%>
      <%= if @delete_account_confirmation do %>
        <div
          class="fixed inset-0 z-50 overflow-y-auto"
          aria-labelledby="modal-title"
          role="dialog"
          aria-modal="true"
        >
          <div class="flex min-h-full items-end justify-center p-4 text-center sm:items-center sm:p-0">
            <div
              class="fixed inset-0 bg-base-content/50"
              phx-click="close_delete_account_modal"
            >
            </div>
            <div class="relative overflow-hidden rounded-lg bg-base-100 text-left shadow-xl sm:my-8 sm:w-full sm:max-w-lg">
              <div class="p-6">
                <div class="flex items-start gap-4">
                  <div class="flex h-10 w-10 items-center justify-center rounded-full bg-error/20 shrink-0">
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
                      Delete Your Account
                    </h3>
                    <p class="mt-2 text-sm text-base-content/70">
                      This action cannot be undone. This will permanently delete:
                    </p>
                    <ul class="mt-2 text-sm text-base-content/70 list-disc list-inside">
                      <li>Your user account and profile</li>
                      <li>
                        {@tenant_count} {if @tenant_count == 1, do: "company", else: "companies"} where you are the sole admin
                      </li>
                      <li>Your private assistant chats and notification preferences</li>
                      <li>Active records in companies where you are the sole admin</li>
                    </ul>
                    <p class="mt-2 text-sm text-base-content/70">
                      Shared companies keep their accounting records, completed approvals, and audit history.
                      Stored files belonging to deleted companies are removed in the background.
                      Operator-managed backups and external provider copies follow their own retention policies.
                    </p>
                    <.form
                      for={%{}}
                      as={:delete_account}
                      phx-submit="confirm_delete_account"
                      class="mt-4"
                    >
                      <label class="block text-sm font-medium text-base-content mb-1">
                        Type
                        <span class="font-mono bg-base-200 px-1.5 py-0.5 rounded">
                          {@current_user.email}
                        </span>
                        to confirm:
                      </label>
                      <input
                        type="text"
                        name="confirmation_email"
                        autocomplete="off"
                        class="w-full px-3 py-2 border border-neutral rounded-lg focus:outline-none focus:ring-2 focus:ring-error"
                        placeholder="Your email address"
                      />
                      <div class="mt-4 flex gap-3 justify-end">
                        <button
                          type="button"
                          phx-click="close_delete_account_modal"
                          class="px-4 py-2 text-sm font-medium text-base-content hover:bg-base-200 rounded-full transition"
                        >
                          Cancel
                        </button>
                        <button
                          type="submit"
                          class="px-4 py-2 text-sm font-medium bg-error text-white rounded-full hover:bg-error/80 transition cursor-poiner"
                        >
                          Delete Account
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

  @impl true
  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset =
      socket.assigns.current_user
      |> Accounts.change_user_profile(user_params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"user" => user_params}, socket) do
    user_params = sanitize_default_tenant(user_params, socket.assigns.tenant_options)

    case Accounts.update_user_profile(socket.assigns.current_user, user_params) do
      {:ok, user} ->
        socket =
          socket
          |> assign(:current_user, user)
          |> assign(:form, to_form(Accounts.change_user_profile(user)))
          |> put_flash(:success, "Settings updated successfully")

        {:noreply, socket}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event(
        "toggle_notification_preference",
        %{"category" => category, "enabled" => enabled},
        socket
      ) do
    tenant = socket.assigns.current_tenant
    user = socket.assigns.current_user
    enabled? = enabled == "true"

    case NotificationPreferences.set_email_enabled(
           tenant.id,
           user.id,
           category,
           enabled?,
           actor: socket.assigns[:actor]
         ) do
      {:ok, _preference} ->
        socket =
          socket
          |> maybe_load_notification_preferences()
          |> put_flash(:success, "Notification preferences updated")

        {:noreply, socket}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Unable to update notification preferences")}
    end
  end

  def handle_event("start_totp_setup", _params, socket) do
    if Accounts.sudo_mode?(socket.assigns.current_user) do
      {:noreply,
       assign(socket, totp_setup_mode: true, totp_secret: TOTP.generate_secret(), totp_error: nil)}
    else
      {:noreply,
       put_flash(socket, :error, "Log out and sign in again before changing security settings.")}
    end
  end

  def handle_event("verify_totp", %{"code" => code}, socket) do
    result =
      with :ok <-
             RateLimit.check(
               {:mfa_settings, socket.assigns.current_user.id},
               5,
               60_000
             ),
           do: TOTP.enable(socket.assigns.current_user, socket.assigns.totp_secret, code)

    case result do
      {:ok, user} ->
        {:noreply,
         assign(socket,
           current_user: user,
           totp_enabled: true,
           totp_setup_mode: false,
           totp_secret: nil,
           totp_error: nil
         )}

      _ ->
        {:noreply,
         assign(
           socket,
           :totp_error,
           "Invalid code or expired authentication. Sign in again and retry."
         )}
    end
  end

  def handle_event("cancel_totp_setup", _params, socket) do
    {:noreply, assign(socket, totp_setup_mode: false, totp_secret: nil, totp_error: nil)}
  end

  def handle_event("disable_totp", %{"code" => code}, socket) do
    result =
      with :ok <-
             RateLimit.check(
               {:mfa_settings, socket.assigns.current_user.id},
               5,
               60_000
             ),
           do: TOTP.disable(socket.assigns.current_user, code)

    case result do
      {:ok, user} ->
        {:noreply, assign(socket, current_user: user, totp_enabled: false, totp_error: nil)}

      _ ->
        {:noreply, assign(socket, :totp_error, "Invalid authenticator code.")}
    end
  end

  # Account Deletion Flow
  def handle_event("open_delete_account_modal", _params, socket) do
    {:noreply, assign(socket, :delete_account_confirmation, true)}
  end

  def handle_event("close_delete_account_modal", _params, socket) do
    {:noreply, assign(socket, :delete_account_confirmation, false)}
  end

  def handle_event("confirm_delete_account", %{"confirmation_email" => email}, socket) do
    user = socket.assigns.current_user

    if String.trim(email) == user.email do
      case Accounts.delete_user_account(user) do
        {:ok, _deleted_user} ->
          {:noreply,
           socket
           |> put_flash(:success, "Your account has been deleted")
           |> redirect(to: ~p"/log-in")}

        {:error, reason} ->
          Logger.error("Failed to delete user account: #{inspect(reason)}")

          {:noreply,
           socket
           |> assign(:delete_account_confirmation, false)
           |> put_flash(:error, "Failed to delete account")}
      end
    else
      {:noreply,
       put_flash(socket, :error, "Email doesn't match. Please type your exact email address.")}
    end
  end

  defp tenant_options(user_tenants) do
    user_tenants
    |> Enum.map(fn tu -> {tu.tenant && tu.tenant.name, tu.tenant_id} end)
    |> Enum.reject(fn {name, _id} -> is_nil(name) end)
  end

  defp sanitize_default_tenant(params, tenant_options) do
    allowed_ids = MapSet.new(Enum.map(tenant_options, fn {_name, id} -> id end))

    case Map.get(params, "default_tenant_id") do
      nil ->
        params

      "" ->
        Map.put(params, "default_tenant_id", nil)

      id ->
        if MapSet.member?(allowed_ids, id),
          do: params,
          else: Map.delete(params, "default_tenant_id")
    end
  end

  defp maybe_load_notification_preferences(socket) do
    if connected?(socket) do
      tenant = socket.assigns.current_tenant
      user = socket.assigns.current_user
      tenant_user = socket.assigns.current_tenant_user

      case NotificationPreferences.list_effective(
             tenant.id,
             user.id,
             tenant_user && tenant_user.role,
             actor: socket.assigns[:actor]
           ) do
        {:ok, preferences} -> assign(socket, :notification_preferences, preferences)
        {:error, _reason} -> socket
      end
    else
      socket
    end
  end
end
