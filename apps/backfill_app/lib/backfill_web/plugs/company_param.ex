# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.CompanyParam do
  @moduledoc """
  Opens a page on a given company: `GET /inbox?company=<tenant_id>` makes that company
  current when the user belongs to it, then redirects to the same page without the
  parameter. Logged-out requests pass through so the login return address keeps it.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]

  alias BackfillWeb.CompanySwitch

  def init(opts), do: opts

  def call(%{method: "GET"} = conn, _opts) do
    conn = fetch_query_params(conn)
    user = conn.assigns[:current_user]

    case conn.query_params do
      %{"company" => company} when not is_nil(user) ->
        conn
        |> maybe_switch(user, company)
        |> redirect(to: path_without_company(conn))
        |> halt()

      _params ->
        conn
    end
  end

  def call(conn, _opts), do: conn

  defp maybe_switch(conn, user, company) when is_binary(company) do
    if CompanySwitch.allowed?(user, company),
      do: put_session(conn, :current_tenant_id, company),
      else: conn
  end

  defp maybe_switch(conn, _user, _company), do: conn

  # "//host/..." would be another origin: fall back to the dashboard.
  defp path_without_company(%{request_path: "//" <> _}), do: "/dashboard"

  defp path_without_company(conn) do
    case conn.query_params |> Map.delete("company") |> URI.encode_query() do
      "" -> conn.request_path
      query -> conn.request_path <> "?" <> query
    end
  end
end
