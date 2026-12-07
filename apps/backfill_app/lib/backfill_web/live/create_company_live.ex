# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CreateCompanyLive do
  @moduledoc """
  LiveView for creating a new company/tenant.

  Allows authenticated users to create additional companies they can switch between.
  Creates a local company and native user membership.
  """
  use BackfillWeb, :live_view

  alias Backfill.Domains.Platform
  alias Backfill.Tenants

  require Logger

  @impl true
  def mount(_params, _session, socket) do
    form = to_form(%{"company_name" => ""})

    socket =
      socket
      |> assign(:page_title, "Create Company")
      |> assign(:form, form)
      |> assign(:submitting, false)
      |> assign(:errors, %{})

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-md mx-auto min-h-full flex items-center justify-center py-12">
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title text-2xl mb-2">Create a New Company</h2>
          <p class="text-base-content/70 mb-6">
            Set up a new company to manage separate books and data.
          </p>

          <.form for={@form} phx-submit="submit" phx-change="validate" class="space-y-6">
            <div class="form-control">
              <label class="label" for="company_name">
                <span class="label-text font-medium">Company Name</span>
              </label>
              <input
                type="text"
                id="company_name"
                name="company_name"
                value={@form[:company_name].value}
                placeholder="Acme Corp"
                required
                class={[
                  "input input-bordered w-full",
                  @errors["company_name"] && "input-error"
                ]}
              />
              <%= if @errors["company_name"] do %>
                <label class="label">
                  <span class="label-text-alt text-error">{@errors["company_name"]}</span>
                </label>
              <% end %>
            </div>

            <div class="flex gap-3">
              <.link navigate={~p"/dashboard"} class="btn btn-ghost flex-1">
                Cancel
              </.link>
              <button
                type="submit"
                disabled={@submitting}
                class={["btn btn-primary flex-1", @submitting && "btn-disabled opacity-70"]}
              >
                <%= if @submitting do %>
                  <span class="loading loading-spinner loading-sm"></span> Creating...
                <% else %>
                  Create Company
                <% end %>
              </button>
            </div>
          </.form>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    form = to_form(%{"company_name" => params["company_name"] || ""})
    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("submit", params, socket) do
    company_name = String.trim(params["company_name"] || "")

    if company_name == "" do
      {:noreply, assign(socket, errors: %{"company_name" => "Company name is required"})}
    else
      socket = assign(socket, submitting: true, errors: %{})
      send(self(), {:do_create_company, company_name})
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:do_create_company, company_name}, socket) do
    user = socket.assigns.current_user
    slug = Tenants.unique_slugify(company_name)

    result =
      Backfill.Repo.transact(fn ->
        with {:ok, tenant} <-
               create_local_tenant(company_name, slug, user.email, socket.assigns[:actor]),
             {:ok, _membership} <-
               Platform.create_tenant_user(
                 %{user_id: user.id, tenant_id: tenant.id, role: :admin},
                 tenant: tenant.id,
                 actor: socket.assigns[:actor]
               ) do
          {:ok, tenant}
        end
      end)

    case result do
      {:ok, tenant} ->
        # Redirect to switch endpoint which will set the session and redirect to dashboard
        token = BackfillWeb.CompanySwitchController.sign_switch_token(tenant.id)

        {:noreply,
         socket
         |> put_flash(:success, "Company \"#{tenant.name}\" created successfully!")
         |> redirect(to: ~p"/companies/switch/#{tenant.id}?token=#{token}")}

      {:error, %{body: %{"error_type" => error}}}
      when error in ["organization_slug_already_exists", "organization_slug_already_used"] ->
        {:noreply,
         socket
         |> assign(submitting: false)
         |> assign(
           errors: %{
             "company_name" =>
               "A company with a similar name already exists. Please try a different name."
           }
         )}

      {:error, reason} ->
        Logger.error("Company creation failed: #{inspect(reason)}")

        {:noreply,
         socket
         |> assign(submitting: false)
         |> put_flash(:error, "Something went wrong. Please try again.")}
    end
  end

  defp create_local_tenant(name, slug, user_email, actor) do
    Tenants.create_tenant(
      %{
        name: name,
        slug: slug,
        email: user_email,
        onboarding_step: :welcome
      },
      actor: actor
    )
  end
end
