# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Company.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  describe "GET /v1/company" do
    test "returns the company the key belongs to", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["documents:write"]})

      body = conn |> bearer_auth(client) |> get("/v1/company") |> json_response(200)

      assert body == %{
               "object" => "company",
               "id" => client.tenant.id,
               "name" => client.tenant.name
             }
    end

    test "answers a read-only key too", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      body = conn |> bearer_auth(client) |> get("/v1/company") |> json_response(200)

      assert body["id"] == client.tenant.id
    end

    test "rejects a request without a key", %{conn: conn} do
      assert conn |> get("/v1/company") |> json_response(401)
    end
  end

  defp bearer_auth(conn, client) do
    put_req_header(conn, "authorization", "Bearer #{client.token}")
  end
end
