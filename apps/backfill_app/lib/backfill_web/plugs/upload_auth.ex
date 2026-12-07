# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.UploadAuth do
  @moduledoc """
  Auth plug for the Upload widget contract endpoints.

  Supports two callers:
  - Admin UI (session-authenticated admin user + CSRF-protected)
  - External widget/API callers (HMAC signature via `ApiAuth`)
  """

  import Plug.Conn

  alias Backfill.Actor
  alias Backfill.TenantContext
  alias BackfillWeb.BrowserApi
  alias BackfillWeb.Plugs.ApiAuth

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      admin_authenticated?(conn) ->
        conn
        |> ensure_actor()
        |> maybe_verify_csrf()

      session_authenticated?(conn) ->
        forbidden(conn)

      true ->
        authenticate_token(conn)
    end
  end

  defp authenticate_token(conn) do
    case BrowserApi.verify_conn(conn) do
      {:ok, context} ->
        TenantContext.put(context.tenant.id)

        conn
        |> assign(:current_user, context.user)
        |> assign(:current_tenant_id, context.tenant.id)
        |> assign(:current_tenant, context.tenant)
        |> assign(:current_tenant_user, context.tenant_user)
        |> assign(:actor, context.actor)
        |> register_before_send(fn conn ->
          TenantContext.clear()
          conn
        end)

      :error ->
        ApiAuth.call(conn, [])
    end
  end

  defp admin_authenticated?(conn) do
    case {conn.assigns[:current_user], conn.assigns[:actor], conn.assigns[:current_tenant_user]} do
      {%{}, actor, _tenant_user} when not is_nil(actor) ->
        Actor.admin?(actor)

      {%{}, _actor, %{role: :admin}} ->
        true

      _ ->
        false
    end
  end

  defp session_authenticated?(conn), do: match?(%{}, conn.assigns[:current_user])

  defp ensure_actor(%{assigns: %{actor: %Backfill.Actor{}}} = conn), do: conn

  defp ensure_actor(conn) do
    assign(
      conn,
      :actor,
      Backfill.Actor.new(
        conn.assigns.current_user,
        conn.assigns.current_tenant,
        conn.assigns.current_tenant_user
      )
    )
  end

  defp maybe_verify_csrf(%Plug.Conn{method: method} = conn)
       when method in ["GET", "HEAD", "OPTIONS"] do
    conn
  end

  defp maybe_verify_csrf(conn) do
    Plug.CSRFProtection.call(conn, Plug.CSRFProtection.init([]))
  rescue
    Plug.CSRFProtection.InvalidCSRFTokenError ->
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(:forbidden, Jason.encode!(%{error: "Invalid CSRF token"}))
      |> halt()
  end

  defp forbidden(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(:forbidden, Jason.encode!(%{error: "Admin access required"}))
    |> halt()
  end
end
