# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CompanySwitchController do
  @moduledoc """
  Handles company/tenant switching for users who belong to multiple organizations.

  Uses session-based approach: stores the selected tenant_id in the Phoenix session
  which is then read by the UserAuth plug to set the current tenant context.
  """
  use BackfillWeb, :controller

  alias Backfill.Accounts
  alias Backfill.TokenSalts
  alias BackfillWeb.TenantResolver

  @doc """
  Generates a signed token for use in LiveView redirects to the GET switch route.
  """
  def sign_switch_token(tenant_id) do
    Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), tenant_id)
  end

  def switch_signed(conn, %{"tenant_id" => tenant_id} = params) do
    case Phoenix.Token.verify(BackfillWeb.Endpoint, token_salt(), params["token"] || "",
           max_age: 60
         ) do
      {:ok, ^tenant_id} ->
        do_switch(conn, tenant_id)

      _ ->
        conn
        |> put_flash(:error, "Invalid or expired switch link.")
        |> redirect(to: ~p"/dashboard")
    end
  end

  def switch(conn, %{"tenant_id" => tenant_id}), do: do_switch(conn, tenant_id)

  defp do_switch(conn, tenant_id) do
    user = conn.assigns.current_user

    primary_id = TenantResolver.primary_tenant_id()

    cond do
      is_nil(user) ->
        conn
        |> put_flash(:error, "You must be logged in to switch companies.")
        |> redirect(to: ~p"/log-in")

      primary_id && primary_id != tenant_id ->
        conn
        |> put_flash(:error, "This installation is configured for one company.")
        |> redirect(to: ~p"/dashboard")

      true ->
        case Accounts.get_tenant_user_for_user_and_tenant(user.id, tenant_id) do
          {:ok, %{invite_status: :accepted} = tenant_user} ->
            conn
            |> put_session(:current_tenant_id, tenant_id)
            |> put_flash(:info, "Switched to #{tenant_user.tenant.name}")
            |> redirect(to: ~p"/dashboard")

          _ ->
            conn
            |> put_flash(:error, "You don't have access to that company.")
            |> redirect(to: ~p"/dashboard")
        end
    end
  end

  defp token_salt, do: TokenSalts.salt!(:company_switch)
end
