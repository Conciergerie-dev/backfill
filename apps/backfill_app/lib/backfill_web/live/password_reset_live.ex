# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PasswordResetLive do
  use BackfillWeb, :live_view

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Set your password",
       form: to_form(%{}, as: :user),
       token: params["token"]
     ), layout: {BackfillWeb.Layouts, :onboarding}}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-md py-12">
      <div class="rounded-lg border border-neutral/40 bg-base-100 p-8 shadow-lg">
        <h1 class="text-2xl font-bold">Set your password</h1>
        <%= if @token do %>
          <.form for={@form} id="reset-password-form" action={"/reset-password/" <> URI.encode(@token)} method="post" class="mt-6 space-y-5">
            <.input field={@form[:password]} type="password" label="New password" autocomplete="new-password" minlength="12" maxlength="72" required />
            <.input field={@form[:password_confirmation]} type="password" label="Confirm password" autocomplete="new-password" required />
            <button class="btn btn-primary w-full">Save password</button>
          </.form>
        <% else %>
          <p class="mt-4">Already have an account? Enter your email to set or reset your password.</p>
          <.form for={@form} id="request-password-form" action="/reset-password" method="post" class="mt-6 space-y-5">
            <.input field={@form[:email]} type="email" label="Email" autocomplete="username" required />
            <button class="btn btn-primary w-full">Send password instructions</button>
          </.form>
        <% end %>
        <a href="/log-in" class="link block mt-6">Back to login</a>
      </div>
    </div>
    """
  end
end
