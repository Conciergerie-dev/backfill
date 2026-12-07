# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LoginLive do
  use BackfillWeb, :live_view

  @impl true
  def mount(params, session, socket) do
    return_to =
      BackfillWeb.AuthReturnTo.safe_path(params["return_to"]) ||
        BackfillWeb.AuthReturnTo.safe_path(session["return_to"])

    {:ok,
     assign(socket, page_title: "Log In", form: to_form(%{}, as: :user), return_to: return_to),
     layout: {BackfillWeb.Layouts, :onboarding}}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-md py-12">
      <div class="rounded-lg border border-neutral/40 bg-base-100 p-8 shadow-lg">
        <h1 class="text-2xl font-bold text-center">Welcome back</h1>
        <.form for={@form} id="login-form" action="/log-in" method="post" class="space-y-5">
          <input type="hidden" name="return_to" value={@return_to} />
          <.input field={@form[:email]} type="email" label="Email" autocomplete="username" required />
          <.input field={@form[:password]} type="password" label="Password" autocomplete="current-password" required />
          <button type="submit" class="btn btn-primary w-full">Log in</button>
        </.form>
        <p class="mt-6 text-sm"><a href="/reset-password" class="link">Set or reset your password</a></p>
        <p class="mt-4 text-sm">Contact your Backfill admin for an account.</p>
      </div>
    </div>
    """
  end
end
