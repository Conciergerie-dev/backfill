# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.AdminAuthHook do
  @moduledoc """
  LiveView hook that requires a current native session and system admin access.

  Checks the REAL user (not impersonated), so a system admin
  impersonating a non-admin can still access /admin pages. Revalidates authority
  before events, navigation and messages, including operational dashboard actions.
  """
  import Phoenix.Component
  import Phoenix.LiveView

  alias BackfillWeb.Plugs.UserAuth

  def on_mount(:require_system_admin, _params, session, socket) do
    socket =
      assign(
        socket,
        :admin_auth_session,
        Map.take(session, ["user_token", "current_user_id", "current_tenant_id"])
      )

    with {:cont, socket} <- refresh(socket) do
      socket =
        socket
        |> attach_hook(:system_admin_events, :handle_event, fn _event, _params, socket ->
          refresh(socket)
        end)
        |> attach_hook(:system_admin_messages, :handle_info, fn _message, socket ->
          refresh(socket)
        end)

      refresh_navigation = fn _params, _uri, socket -> refresh(socket) end

      socket =
        if socket.router do
          attach_hook(socket, :system_admin_navigation, :handle_params, refresh_navigation)
        else
          socket
        end

      {:cont, socket}
    end
  end

  defp refresh(socket) do
    case UserAuth.authenticate_session(socket.assigns.admin_auth_session) do
      {:ok, %{is_system_admin: true}, _tenant, _membership, _token} ->
        {:cont, socket}

      {:ok, _user, _tenant, _membership, _token} ->
        {:halt,
         socket
         |> put_flash(:error, "You don't have access to the admin panel.")
         |> redirect(to: "/dashboard")}

      _ ->
        {:halt, redirect(socket, to: "/log-in")}
    end
  end
end
