# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RequireSystemAdmin do
  @moduledoc """
  Plug that requires system admin privileges.

  This plug must be used after authentication. It checks if
  `conn.assigns.current_user.is_system_admin` is true and returns
  403 Forbidden if not.

  Protected routes include:
  - Oban Web dashboard (`/oban`)
  - Phoenix LiveDashboard (`/dev/dashboard` in prod)
  - Future internal ops routes

  ## Usage

      pipeline :require_system_admin do
        plug BackfillWeb.Plugs.UserAuth
        plug BackfillWeb.Plugs.RequireUserAuth
        plug BackfillWeb.Plugs.RequireSystemAdmin
      end

      scope "/" do
        pipe_through [:browser, :require_system_admin]
        oban_dashboard("/oban")
      end
  """
  import Plug.Conn
  import Phoenix.Controller

  def init(opts), do: opts

  def call(conn, _opts) do
    user = conn.assigns[:current_user]

    if user && user.is_system_admin do
      conn
    else
      conn
      |> put_status(:forbidden)
      |> put_view(BackfillWeb.ErrorHTML)
      |> render("403.html")
      |> halt()
    end
  end
end
