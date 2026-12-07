# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RequireUserAuth do
  @moduledoc """
  Plug that requires native authentication.

  This plug must be used after `UserAuth` in the pipeline. It checks if
  `conn.assigns.current_user` is set and redirects to login if not.

  ## Usage

      pipeline :require_auth do
        plug BackfillWeb.Plugs.UserAuth
        plug BackfillWeb.Plugs.RequireUserAuth
      end

      scope "/" do
        pipe_through [:browser, :require_auth]
        oban_dashboard("/oban")
      end
  """
  import Plug.Conn
  import Phoenix.Controller

  alias BackfillWeb.AuthReturnTo

  def init(opts), do: opts

  def call(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> AuthReturnTo.put_current_path()
      |> redirect(to: "/log-in")
      |> halt()
    end
  end
end
