# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.StickyAuth do
  @moduledoc "Authenticates persistent child LiveViews against current native sessions."

  import Phoenix.Component
  import Phoenix.LiveView

  alias Backfill.Accounts.Authentication
  alias Backfill.Actor
  alias Backfill.Permissions
  alias BackfillWeb.TenantResolver

  def on_mount(permission, _params, session, socket) do
    socket =
      socket
      |> assign(:sticky_auth_session, Map.take(session, ["user_token", "current_tenant_id"]))
      |> assign(:sticky_auth_permission, permission)

    case refresh(socket) do
      {:ok, socket} ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Backfill.PubSub, "user:#{socket.assigns.current_user.id}")
        end

        socket =
          socket
          |> attach_hook(:sticky_session_events, :handle_event, fn _event, _params, socket ->
            refresh_hook(socket)
          end)
          |> attach_hook(:sticky_session_messages, :handle_info, &handle_info/2)

        {:cont, socket}

      {:error, socket} ->
        {:halt, socket}
    end
  end

  @doc "Rechecks the native token, selected membership, and permission before upload progress."
  def refresh(socket) do
    session = socket.assigns[:sticky_auth_session] || %{}

    with token when is_binary(token) <- session["user_token"],
         {:ok, tenant_id} <- Ecto.UUID.cast(session["current_tenant_id"]),
         {:ok, user, %{id: ^tenant_id} = tenant, membership} <-
           TenantResolver.session_context(
             Authentication.get_user_by_session_token(token),
             tenant_id
           ),
         actor = Actor.new(user, tenant, membership),
         true <- Permissions.has_permission?(actor, socket.assigns.sticky_auth_permission) do
      {:ok,
       socket
       |> assign(:current_user, user)
       |> assign(:current_tenant, tenant)
       |> assign(:current_tenant_user, membership)
       |> assign(:tenant, tenant)
       |> assign(:actor, actor)}
    else
      _ -> {:error, redirect(socket, to: "/log-in")}
    end
  end

  defp refresh_hook(socket) do
    case refresh(socket) do
      {:ok, socket} -> {:cont, socket}
      {:error, socket} -> {:halt, socket}
    end
  end

  defp handle_info({event, user_id}, socket)
       when event in [:user_deactivated, :force_logout] do
    if user_id == socket.assigns.current_user.id do
      {:halt, redirect(socket, to: "/log-in")}
    else
      {:halt, socket}
    end
  end

  defp handle_info(_message, socket), do: refresh_hook(socket)
end
