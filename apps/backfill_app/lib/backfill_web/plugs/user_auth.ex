# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.UserAuth do
  @moduledoc "Loads the native session and current, authorized tenant membership."
  import Plug.Conn
  alias Backfill.Accounts.Authentication
  alias BackfillWeb.TenantResolver

  def init(opts), do: opts

  def call(conn, _opts) do
    session = get_session(conn)

    case authenticate_session(session) do
      {:ok, user, tenant, membership, _token} ->
        conn
        |> assign(:current_user, user)
        |> assign(:current_tenant_id, tenant.id)
        |> assign(:current_tenant_user, membership)
        |> assign(:actor, Backfill.Actor.new(user, tenant, membership))

      :error ->
        conn
        |> assign(:current_user, nil)
        |> assign(:current_tenant_id, nil)
        |> assign(:current_tenant_user, nil)
        |> assign(:actor, nil)
    end
  end

  if Application.compile_env(:backfill_core, :environment) == :test do
    def authenticate_session(%{"current_user_id" => id} = session) when is_binary(id) do
      with {:ok, user, tenant, membership} <-
             TenantResolver.session_context(
               Backfill.Accounts.get_user(id),
               session["current_tenant_id"]
             ) do
        {:ok, user, tenant, membership, nil}
      end
    end
  end

  def authenticate_session(%{"user_token" => token} = session) do
    with {:ok, user, tenant, membership} <-
           TenantResolver.session_context(
             Authentication.get_user_by_session_token(token),
             session["current_tenant_id"]
           ) do
      {:ok, user, tenant, membership, token}
    end
  end

  def authenticate_session(_), do: :error
end
