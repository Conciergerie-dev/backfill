# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.OnboardingRedirect do
  @moduledoc """
  Plug that redirects users to the onboarding flow if they need to complete it.

  Checks if the currently selected tenant needs onboarding and redirects to
  `/onboarding` if so.

  ## Usage

  Add to the browser pipeline after authentication:

      plug BackfillWeb.Plugs.OnboardingRedirect

  ## Configuration

  This plug skips redirection for:
  - Paths that start with `/onboarding` (to avoid redirect loops)
  - Authentication paths (`/log-in`, `/log-out`)
  - Health check and programmatic API paths
  - When the request has no authenticated actor
  """

  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]

  alias Backfill.Actor
  alias Backfill.Onboarding

  # Exact path matches
  @skip_paths [
    "/onboarding",
    "/log-in",
    "/log-out",
    "/sign-up",
    "/health",
    "/ready",
    "/metrics"
  ]

  # Prefix matches - any path starting with these is skipped
  @skip_prefixes [
    "/onboarding/",
    "/api",
    "/v1",
    "/webhooks",
    "/upload",
    "/uploads",
    "/csv_exports",
    "/bank_feeds",
    "/mcp",
    "/oauth",
    "/dev",
    "/oban"
  ]

  def init(opts), do: opts

  def call(conn, _opts) do
    if should_redirect?(conn) do
      conn
      |> redirect(to: "/onboarding")
      |> halt()
    else
      conn
    end
  end

  defp should_redirect?(conn) do
    case conn.assigns[:actor] do
      %Actor{tenant: tenant} ->
        not skip_path?(conn.request_path) and Onboarding.needs_onboarding?(tenant)

      _ ->
        false
    end
  end

  defp skip_path?(path) do
    Enum.any?(@skip_paths, &(path == &1)) ||
      Enum.any?(@skip_prefixes, &String.starts_with?(path, &1))
  end
end
