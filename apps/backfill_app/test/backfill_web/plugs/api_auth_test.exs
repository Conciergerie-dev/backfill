# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.ApiAuthTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures

  alias Backfill.ApiClients.ApiClient
  alias Backfill.Permissions
  alias Backfill.Repo
  alias BackfillWeb.Plugs.ApiAuth
  import Ecto.Query, only: [from: 2]

  describe "call/2" do
    test "authenticates valid bearer token", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> ApiAuth.call([])

      refute conn.halted
      assert conn.assigns.api_client.id == client.id
      assert conn.assigns.current_tenant.id == client.tenant.id
    end

    test "legacy clients with empty scopes authenticate with no permissions", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      {1, nil} =
        Repo.with_tenant(client.tenant_id, fn ->
          from(api_client in ApiClient, where: api_client.id == ^client.id)
          |> Repo.update_all(set: [scopes: []])
        end)

      conn =
        conn
        |> bearer_auth(client)
        |> ApiAuth.call([])

      refute conn.halted
      assert conn.assigns.actor.scopes == []
      refute Permissions.has_permission?(conn.assigns.actor, "finance:read")
      refute Permissions.has_permission?(conn.assigns.actor, "finance:write")
      refute Permissions.has_permission?(conn.assigns.actor, "reports:read")
    end

    test "rejects missing authorization header", %{conn: conn} do
      conn = ApiAuth.call(conn, [])

      assert conn.halted
      assert conn.status == 401
      assert Jason.decode!(conn.resp_body)["code"] == "unauthorized"
    end

    test "rejects unknown token", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer bf_live_nonexistenttoken123456")
        |> ApiAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end

    test "rejects expired token", %{conn: conn} do
      client =
        api_client_fixture(%{
          expires_at: DateTime.add(DateTime.utc_now(), -60, :second)
        })

      conn =
        conn
        |> bearer_auth(client)
        |> ApiAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end

    test "rejects revoked token", %{conn: conn} do
      client = api_client_fixture(%{revoked_at: DateTime.utc_now()})

      conn =
        conn
        |> bearer_auth(client)
        |> ApiAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end

    test "rejects malformed authorization header", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Basic dXNlcjpwYXNz")
        |> ApiAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end

    test "rejects empty bearer token", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer ")
        |> ApiAuth.call([])

      assert conn.halted
      assert conn.status == 401
    end
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
