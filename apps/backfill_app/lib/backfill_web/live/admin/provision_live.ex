# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.ProvisionLive do
  use BackfillWeb, :live_view

  alias Backfill.Actor
  alias Backfill.Admin

  import BackfillWeb.Components.AdminComponents

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Provision Account")
      |> assign(:current_page, :admin_provision)
      |> assign(:fullscreen, true)
      |> assign(:form, to_form(%{"company_name" => "", "invite_email" => ""}, as: :account))
      |> assign(:errors, %{})
      |> assign(:submitting, false)
      |> assign(:provisioned, nil)
      |> assign(:pending_invites, [])
      |> assign(:pending_invites_total, 0)
      |> assign(:pending_invites_page, 1)

    socket =
      if connected?(socket) do
        load_pending_invites(socket)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("provision", %{"account" => params}, socket) do
    socket =
      socket
      |> assign(:submitting, true)
      |> assign(:errors, %{})
      |> assign(:form, to_form(params, as: :account))

    invite_redirect_url = BackfillWeb.Endpoint.url() <> "/reset-password"
    user = socket.assigns[:real_user] || socket.assigns.current_user
    actor = Actor.new(user, nil, nil)

    case Admin.provision_account(params,
           actor: actor,
           invite_redirect_url: invite_redirect_url
         ) do
      {:ok, %{tenant: tenant, tenant_user: tenant_user}} ->
        Admin.log_action(
          user.id,
          "company.provision",
          "tenant",
          tenant.id,
          %{invite_email: tenant_user.invited_email}
        )

        {:noreply,
         socket
         |> assign(:submitting, false)
         |> assign(:form, to_form(%{"company_name" => "", "invite_email" => ""}, as: :account))
         |> assign(:provisioned, %{tenant: tenant, tenant_user: tenant_user})
         |> assign(:pending_invites_page, 1)
         |> load_pending_invites()
         |> put_flash(:success, "Account provisioned and invite sent.")}

      {:error, {:invalid_params, errors}} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> assign(:errors, errors)}

      {:error, :invite_pending} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> assign(:errors, %{"invite_email" => "An invitation is already pending for this email"})}

      {:error, :already_member} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> assign(:errors, %{"invite_email" => "This user is already a member"})}

      {:error, :email_delivery_failed, _details} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> put_flash(:error, "Backfill could not send the invitation.")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:submitting, false)
         |> put_flash(:error, "Account provisioning failed.")}
    end
  end

  def handle_event("revoke_invite", %{"id" => id}, socket) do
    case Admin.revoke_pending_invite(id) do
      {:ok, invite} ->
        Admin.log_action(
          socket.assigns.current_user.id,
          "invite.revoke",
          "tenant_user",
          invite.id,
          %{invite_email: invite.invited_email, tenant_id: invite.tenant_id}
        )

        {:noreply,
         socket
         |> load_pending_invites()
         |> put_flash(:success, "Invite revoked.")}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> load_pending_invites()
         |> put_flash(:error, "Invite is no longer pending.")}

      {:error, :email_delivery_failed} ->
        {:noreply, put_flash(socket, :error, "Backfill could not revoke the invitation.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Invite revocation failed.")}
    end
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    {:noreply,
     socket
     |> assign(:pending_invites_page, String.to_integer(page))
     |> load_pending_invites()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.admin_layout current_page={@current_page} current_user={@current_user}>
      <div class="max-w-5xl space-y-6">
        <div>
          <h1 class="text-2xl font-bold text-base-content">Provision Account</h1>
          <p class="mt-2 text-sm text-base-content/60">
            Create a customer company and send the first admin invite.
          </p>
        </div>

        <div
          :if={@provisioned}
          id="account-provision-result"
          class="mb-6 rounded-lg border border-success/30 bg-success/10 p-4"
        >
          <div class="flex items-start gap-3">
            <.icon name="hero-check-circle" class="mt-0.5 size-5 text-success" />
            <div class="text-sm">
              <p class="font-medium text-base-content">
                {@provisioned.tenant.name} is ready for onboarding.
              </p>
              <p class="mt-1 text-base-content/70">
                Invite sent to {@provisioned.tenant_user.invited_email}. After accepting it,
                they will land in onboarding.
              </p>
              <.link
                navigate={"/admin/companies/#{@provisioned.tenant.id}"}
                class="mt-3 inline-flex items-center gap-1 text-primary hover:underline"
              >
                View company <.icon name="hero-arrow-right" class="size-4" />
              </.link>
            </div>
          </div>
        </div>

        <div class="max-w-3xl rounded-lg border border-neutral/30 bg-base-200 p-6">
          <.form
            for={@form}
            id="account-provision-form"
            phx-submit="provision"
            class="space-y-5"
          >
            <div>
              <.input
                field={@form[:company_name]}
                type="text"
                label="Company name"
                required
                placeholder="Acme Corp"
              />
              <p :if={@errors["company_name"]} class="mt-1 text-sm text-error">
                {@errors["company_name"]}
              </p>
            </div>

            <div>
              <.input
                field={@form[:invite_email]}
                type="email"
                label="Initial admin invite email"
                required
                placeholder="founder@example.com"
              />
              <p :if={@errors["invite_email"]} class="mt-1 text-sm text-error">
                {@errors["invite_email"]}
              </p>
            </div>

            <div class="flex justify-end">
              <button
                type="submit"
                disabled={@submitting}
                class={["btn btn-primary", @submitting && "btn-disabled opacity-70"]}
              >
                <%= if @submitting do %>
                  <span class="loading loading-spinner loading-sm"></span>
                  Provisioning
                <% else %>
                  <.icon name="hero-paper-airplane" class="size-4" />
                  Send Invite
                <% end %>
              </button>
            </div>
          </.form>
        </div>

        <div
          id="pending-invites-panel"
          class="rounded-lg border border-neutral/30 bg-base-200 p-6"
        >
          <div class="mb-4 flex items-center justify-between gap-3">
            <div>
              <h2 class="text-lg font-semibold text-base-content">Pending Invites</h2>
              <p class="mt-1 text-sm text-base-content/60">
                Review and revoke account invites that have not been accepted yet.
              </p>
            </div>
            <span class="badge badge-neutral">{@pending_invites_total} pending</span>
          </div>

          <div class="overflow-x-auto">
            <table class="table table-sm">
              <thead>
                <tr>
                  <th>Company</th>
                  <th>Invite email</th>
                  <th>Role</th>
                  <th>Status</th>
                  <th>Sent</th>
                  <th class="text-right">Actions</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={invite <- @pending_invites} class="hover:bg-base-100">
                  <td class="font-medium">
                    <.link
                      navigate={"/admin/companies/#{invite.tenant_id}"}
                      class="hover:underline"
                    >
                      {invite.tenant_name}
                    </.link>
                  </td>
                  <td>{invite.invited_email}</td>
                  <td><.status_badge status={invite.role} /></td>
                  <td><.status_badge status={:pending} /></td>
                  <td class="text-base-content/60 whitespace-nowrap">
                    {Calendar.strftime(invite.inserted_at, "%b %d, %Y")}
                  </td>
                  <td class="text-right">
                    <button
                      type="button"
                      id={"revoke-invite-#{invite.id}"}
                      phx-click="revoke_invite"
                      phx-value-id={invite.id}
                      data-confirm="Revoke this invite? The recipient will no longer be able to accept it."
                      class="btn btn-xs btn-error btn-outline"
                    >
                      <.icon name="hero-x-mark" class="size-3.5" />
                      Revoke
                    </button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <div :if={@pending_invites == []} class="py-10 text-center text-sm text-base-content/50">
            No pending invites.
          </div>

          <.pagination page={@pending_invites_page} total={@pending_invites_total} />
        </div>
      </div>
    </.admin_layout>
    """
  end

  defp load_pending_invites(socket) do
    {invites, total} = Admin.list_pending_invites(page: socket.assigns.pending_invites_page)

    socket
    |> assign(:pending_invites, invites)
    |> assign(:pending_invites_total, total)
  end
end
