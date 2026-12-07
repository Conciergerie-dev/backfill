# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.TwoFactorLive do
  use BackfillWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Two-factor authentication", form: to_form(%{}, as: :user)),
     layout: {BackfillWeb.Layouts, :onboarding}}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-md py-12">
      <h1 class="text-2xl font-bold">Two-factor authentication</h1>
      <.form for={@form} id="mfa-form" action="/two-factor" method="post" class="mt-6 space-y-5">
        <.input field={@form[:code]} label="Authenticator code" autocomplete="one-time-code" inputmode="numeric" required />
        <button class="btn btn-primary">Verify</button>
      </.form>
      <a href="/log-in" class="link block mt-6">Back to login</a>
    </div>
    """
  end
end
