# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Admin.ImpersonationController do
  use BackfillWeb, :controller

  alias Backfill.Admin
  alias Backfill.TokenSalts
  alias BackfillWeb.TenantResolver

  # Maximum impersonation duration: 15 minutes
  @max_age_seconds 15 * 60

  @doc """
  Start impersonating a user.

  POST /admin/impersonate/:user_id
  An optional tenant_id selects an accepted membership. Single-company installations use the configured primary company.
  """
  def start(conn, %{"user_id" => user_id} = params) do
    case TenantResolver.impersonation_context(user_id, params["tenant_id"]) do
      {:ok, target, tenant, _membership} ->
        start_impersonation(conn, target, tenant.id)

      :error ->
        conn
        |> put_flash(:error, "This user cannot be impersonated in the selected company.")
        |> redirect(to: "/admin/users")
    end
  end

  defp start_impersonation(conn, target_user, resolved_tenant_id) do
    admin_user = conn.assigns.current_user
    user_id = target_user.id

    Admin.log_action(
      admin_user.id,
      "impersonation.start",
      "user",
      user_id,
      %{
        target_email: target_user.email,
        target_user_id: user_id,
        tenant_id: resolved_tenant_id
      },
      to_string(:inet.ntoa(conn.remote_ip))
    )

    # Sign the impersonation context cryptographically
    token =
      Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), %{
        admin_id: admin_user.id,
        target_id: user_id,
        tenant_id: resolved_tenant_id
      })

    conn
    |> put_session(:impersonation_token, token)
    |> put_session(:current_tenant_id, resolved_tenant_id)
    |> put_flash(:info, "Now impersonating #{target_user.email} (expires in 15 minutes)")
    |> redirect(to: "/dashboard")
  end

  @doc """
  Stop impersonating and return to admin panel.

  DELETE /admin/impersonate
  """
  def stop(conn, _params) do
    case verify_impersonation_token(conn) do
      {:ok, %{admin_id: admin_user_id, target_id: impersonated_user_id} = context} ->
        Admin.log_action(
          admin_user_id,
          "impersonation.stop",
          "user",
          impersonated_user_id,
          %{
            target_user_id: impersonated_user_id,
            tenant_id: Map.get(context, :tenant_id)
          },
          to_string(:inet.ntoa(conn.remote_ip))
        )

        # Restore admin's tenant context
        admin_tenant_id =
          case TenantResolver.session_context(conn.assigns.current_user, nil) do
            {:ok, _user, tenant, _membership} -> tenant.id
            :error -> nil
          end

        conn
        |> delete_session(:impersonation_token)
        |> put_session(:current_tenant_id, admin_tenant_id)
        |> put_flash(:info, "Impersonation ended.")
        |> redirect(to: "/admin/users")

      _ ->
        conn
        |> delete_session(:impersonation_token)
        |> redirect(to: "/admin")
    end
  end

  @doc """
  Verifies the impersonation token and returns the signed context.

  Returns `{:ok, context}` if valid and not expired, `{:error, reason}` otherwise.
  The token automatically expires after #{div(@max_age_seconds, 60)} minutes.
  """
  def verify_impersonation_token(conn) do
    case get_session(conn, :impersonation_token) do
      nil ->
        {:error, :no_token}

      token ->
        Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), token, max_age: @max_age_seconds)
    end
  end

  defp token_salt, do: TokenSalts.salt!(:impersonation)
end
