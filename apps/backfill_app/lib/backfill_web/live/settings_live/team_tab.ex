# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.TeamTab do
  use BackfillWeb, :live_component

  alias Backfill.UserManagement

  import BackfillWeb.Components.Modal
  import BackfillWeb.CoreComponents, only: [styled_select: 1]
  import BackfillWeb.SettingsLive, only: [settings_card: 1]

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, :tenant, assigns.tenant)
    socket = assign(socket, :current_user, assigns.current_user)
    socket = assign(socket, :actor, assigns.actor)

    socket =
      if connected?(socket) && !socket.assigns[:loaded] do
        socket
        |> load_team_data()
        |> assign(:loaded, true)
      else
        socket
        |> assign(:team_members, [])
        |> assign(:invite_form, %{"email" => "", "role" => "member"})
        |> assign(:invite_form_id, "invite-form-0")
        |> assign(:invite_error, nil)
        |> assign(:user_to_remove, nil)
        |> assign(:loaded, false)
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-center justify-between">
        <div>
          <h2 class="text-lg font-semibold text-base-content">Team Members</h2>
          <p class="text-sm text-base-content/60">
            Manage who has access to this company.
          </p>
        </div>
      </div>

      <%!-- Invite Form --%>
      <.settings_card
        title="Invite Team Member"
        description="Send an invitation to join this company."
      >
        <.form
          for={%{}}
          as={:invite}
          id={@invite_form_id}
          phx-submit="invite_user"
          phx-target={@myself}
          class="space-y-4"
        >
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Email Address</label>
              <input
                type="email"
                name="invite[email]"
                value={@invite_form["email"]}
                placeholder="colleague@example.com"
                required
                class="w-full px-3 py-2 border border-neutral rounded-lg bg-base-100 text-base-content focus:outline-none focus:ring-2 focus:ring-primary"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Role</label>
              <.styled_select
                name="invite[role]"
                value={@invite_form["role"]}
                options={[
                  {"Admin", "admin"},
                  {"Accountant", "accountant"},
                  {"Member", "member"},
                  {"Viewer", "viewer"}
                ]}
              />
            </div>
          </div>
          <%= if @invite_error do %>
            <div class="text-sm text-error">{@invite_error}</div>
          <% end %>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Sending..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Send Invitation
            </button>
          </div>
        </.form>
      </.settings_card>

      <%!-- Team Members List --%>
      <.settings_card title="Current Team" description="Users who have access to this company.">
        <%= if Enum.empty?(@team_members) do %>
          <p class="text-sm text-base-content/60">No team members found.</p>
        <% else %>
          <div class="overflow-hidden rounded-lg border border-neutral/50">
            <table class="w-full">
              <thead class="bg-base-200/50 border-b border-neutral/50">
                <tr>
                  <th class="px-4 py-3 text-left text-xs font-semibold uppercase tracking-wider text-base-content/60">
                    User
                  </th>
                  <th class="px-4 py-3 text-left text-xs font-semibold uppercase tracking-wider text-base-content/60">
                    Role
                  </th>
                  <th class="px-4 py-3 text-left text-xs font-semibold uppercase tracking-wider text-base-content/60">
                    Status
                  </th>
                  <th class="px-4 py-3 text-right text-xs font-semibold uppercase tracking-wider text-base-content/60">
                    Actions
                  </th>
                </tr>
              </thead>
              <tbody class="divide-y divide-neutral/50">
                <%= for tu <- @team_members do %>
                  <tr class="hover:bg-base-200/30">
                    <td class="px-4 py-3">
                      <%= if tu.user do %>
                        <div class="font-medium text-base-content">{tu.user.email}</div>
                        <%= if tu.user.name do %>
                          <div class="text-xs text-base-content/60">{tu.user.name}</div>
                        <% end %>
                      <% else %>
                        <div class="font-medium text-base-content">{tu.invited_email}</div>
                        <div class="text-xs text-base-content/50 italic">Pending invitation</div>
                      <% end %>
                    </td>
                    <td class="px-4 py-3">
                      <%= if tu.user && tu.user.id != @current_user.id do %>
                        <.styled_select
                          name={"role-#{tu.id}"}
                          value={to_string(tu.role)}
                          options={[
                            {"Admin", "admin"},
                            {"Accountant", "accountant"},
                            {"Member", "member"},
                            {"Viewer", "viewer"}
                          ]}
                          phx-change="change_role"
                          phx-target={@myself}
                          phx-value-tenant-user-id={tu.id}
                        />
                      <% else %>
                        <span class={[
                          "px-2 py-1 text-xs font-medium rounded-full",
                          tu.role == :admin && "bg-primary/10 text-primary",
                          tu.role == :accountant && "bg-info/10 text-info",
                          tu.role == :member && "bg-base-200 text-base-content/70",
                          tu.role == :viewer && "bg-neutral/10 text-base-content/60"
                        ]}>
                          {String.capitalize(to_string(tu.role))}
                        </span>
                      <% end %>
                    </td>
                    <td class="px-4 py-3">
                      <span class={[
                        "px-2 py-1 text-xs font-medium rounded-full",
                        tu.invite_status == :accepted && "bg-success/10 text-success",
                        tu.invite_status == :pending && "bg-warning/10 text-warning"
                      ]}>
                        {String.capitalize(to_string(tu.invite_status))}
                      </span>
                    </td>
                    <td class="px-4 py-3 text-right">
                      <%= if tu.user && tu.user.id == @current_user.id do %>
                        <span class="text-xs text-base-content/40">You</span>
                      <% else %>
                        <button
                          phx-click="show_remove_modal"
                          phx-target={@myself}
                          phx-value-tenant-user-id={tu.id}
                          class="px-2 py-1 text-xs font-medium text-error hover:bg-error/10 rounded transition"
                        >
                          Remove
                        </button>
                      <% end %>
                    </td>
                  </tr>
                <% end %>
              </tbody>
            </table>
          </div>
        <% end %>
      </.settings_card>

      <%!-- Remove User Confirmation Modal --%>
      <.confirm_dialog
        :if={@user_to_remove}
        title="Remove Team Member"
        on_cancel="close_remove_modal"
        on_confirm="confirm_remove_user"
        confirm_label="Remove"
        dangerous={true}
        phx_target={@myself}
        confirm_values={%{"phx-value-tenant-user-id" => @user_to_remove.id}}
      >
        <p class="text-sm text-base-content/70">
          Are you sure you want to remove
          <span class="font-medium">
            {if @user_to_remove.user,
              do: @user_to_remove.user.email,
              else: @user_to_remove.invited_email}
          </span>
          from this company? They will lose access immediately.
        </p>
      </.confirm_dialog>
    </div>
    """
  end

  # ========================================
  # Event Handlers
  # ========================================

  @impl true
  def handle_event("invite_user", %{"invite" => params}, socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns.actor
    email = String.trim(params["email"] || "")
    role = parse_team_role(params["role"])

    invite_redirect_url = BackfillWeb.Endpoint.url() <> "/reset-password"

    case UserManagement.invite_user(tenant, email,
           role: role,
           actor: actor,
           invite_redirect_url: invite_redirect_url
         ) do
      {:ok, _tenant_user} ->
        {:noreply,
         socket
         |> assign(:invite_form, %{"email" => "", "role" => "member"})
         |> assign(:invite_form_id, "invite-form-#{System.unique_integer([:positive])}")
         |> assign(:invite_error, nil)
         |> load_team_data()
         |> notify_flash(:success, "Invitation sent to #{email}")}

      {:error, :already_member} ->
        {:noreply, assign(socket, :invite_error, "This user is already a member of this company")}

      {:error, :invite_pending} ->
        {:noreply,
         assign(socket, :invite_error, "An invitation is already pending for this email")}

      {:error, :email_delivery_failed, _details} ->
        {:noreply, assign(socket, :invite_error, "Failed to send invitation. Please try again.")}

      {:error, _reason} ->
        {:noreply, assign(socket, :invite_error, "Failed to invite user")}
    end
  end

  def handle_event("change_role", %{"tenant-user-id" => tu_id} = params, socket) do
    actor = socket.assigns.actor
    new_role_str = params["role-#{tu_id}"]
    new_role = parse_team_role(new_role_str)

    tenant_user = Enum.find(socket.assigns.team_members, &(&1.id == tu_id))

    if tenant_user do
      case UserManagement.update_user_role(tenant_user, new_role, actor: actor) do
        {:ok, _updated} ->
          {:noreply,
           socket
           |> load_team_data()
           |> notify_flash(:success, "Role updated successfully")}

        {:error, :cannot_demote_sole_admin} ->
          {:noreply, notify_flash(socket, :error, "Cannot demote the only admin")}

        {:error, _reason} ->
          {:noreply, notify_flash(socket, :error, "Failed to update role")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("show_remove_modal", %{"tenant-user-id" => tu_id}, socket) do
    user_to_remove = Enum.find(socket.assigns.team_members, &(&1.id == tu_id))
    {:noreply, assign(socket, :user_to_remove, user_to_remove)}
  end

  def handle_event("close_remove_modal", _params, socket) do
    {:noreply, assign(socket, :user_to_remove, nil)}
  end

  def handle_event("confirm_remove_user", %{"tenant-user-id" => tu_id}, socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns.actor
    tenant_user = Enum.find(socket.assigns.team_members, &(&1.id == tu_id))

    if tenant_user do
      case UserManagement.remove_user(tenant, tenant_user, actor: actor) do
        :ok ->
          {:noreply,
           socket
           |> assign(:user_to_remove, nil)
           |> load_team_data()
           |> notify_flash(:success, "Team member removed")}

        {:error, :cannot_remove_self} ->
          {:noreply,
           socket
           |> assign(:user_to_remove, nil)
           |> notify_flash(:error, "You cannot remove yourself")}

        {:error, :cannot_remove_sole_admin} ->
          {:noreply,
           socket
           |> assign(:user_to_remove, nil)
           |> notify_flash(:error, "Cannot remove the only admin")}

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:user_to_remove, nil)
           |> notify_flash(:error, "Failed to remove team member")}
      end
    else
      {:noreply, assign(socket, :user_to_remove, nil)}
    end
  end

  # ========================================
  # Private Helpers
  # ========================================

  defp notify_flash(socket, kind, msg) do
    send(self(), {:put_flash, kind, msg})
    socket
  end

  defp load_team_data(socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns.actor

    team_members =
      if tenant do
        case UserManagement.list_tenant_users(tenant.id, actor: actor) do
          {:ok, members} -> members
          _ -> []
        end
      else
        []
      end

    socket
    |> assign(:team_members, team_members)
    |> assign(:invite_form, %{"email" => "", "role" => "member"})
    |> assign(:invite_form_id, "invite-form-0")
    |> assign(:invite_error, nil)
    |> assign(:user_to_remove, nil)
  end

  defp parse_team_role("admin"), do: :admin
  defp parse_team_role("accountant"), do: :accountant
  defp parse_team_role("viewer"), do: :viewer
  defp parse_team_role(_), do: :member
end
