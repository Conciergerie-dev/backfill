# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

if Application.compile_env(:backfill_core, :environment) == :test do
  defmodule BackfillWeb.TestSessionController do
    @moduledoc "Compile-time test-only browser session bootstrap."

    use BackfillWeb, :controller

    alias Backfill.Accounts

    def create(conn, %{"user_id" => user_id, "tenant_id" => tenant_id} = params) do
      case Accounts.get_tenant_user_for_user_and_tenant(user_id, tenant_id) do
        {:ok, _membership} ->
          return_to = local_return_to(params["return_to"])

          conn
          |> configure_session(renew: true)
          |> put_session(:current_user_id, user_id)
          |> put_session(:current_tenant_id, tenant_id)
          |> redirect(to: return_to)

        _not_a_member ->
          send_resp(conn, :forbidden, "test actor is not a company member")
      end
    end

    def create(conn, _params),
      do: send_resp(conn, :bad_request, "user_id and tenant_id are required")

    defp local_return_to("//" <> _path), do: "/dashboard"
    defp local_return_to("/\\" <> _path), do: "/dashboard"
    defp local_return_to("/" <> _path = return_to), do: return_to
    defp local_return_to(_return_to), do: "/dashboard"
  end
end
