# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Assistant.Auth do
  alias BackfillWeb.Live.UserAuthHooks

  @moduledoc "Authenticates the sticky panel when its host has not already run the native authentication hook."

  def on_mount(:default, params, session, socket) do
    case socket.assigns[:actor] do
      %Backfill.Actor{user: %{id: _}, tenant: %{id: _}} -> {:cont, socket}
      _ -> UserAuthHooks.on_mount(:require_auth, params, session, socket)
    end
  end
end
