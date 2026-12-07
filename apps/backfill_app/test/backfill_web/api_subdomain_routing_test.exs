# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ApiSubdomainRoutingTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  describe "single origin routing" do
    test "serves OpenAPI on the configured application host", %{conn: conn} do
      assert conn |> get("/openapi.json") |> json_response(200) |> Map.fetch!("openapi") ==
               "3.1.0"
    end

    test "API and upload routes retain authentication on the application host", %{conn: conn} do
      assert conn |> get("/v1/accounts") |> json_response(401)
      assert conn |> recycle() |> post("/bank_feeds/fc_session", %{}) |> response(401)
    end

    test "rejects preflight from an unrelated origin or a different local port", %{conn: conn} do
      for origin <- ["https://attacker.example", "http://localhost:9999"] do
        denied =
          conn
          |> recycle()
          |> put_req_header("origin", origin)
          |> put_req_header("access-control-request-method", "POST")
          |> options("/v1/accounts")

        assert response(denied, 403)
        assert get_resp_header(denied, "access-control-allow-origin") == []
      end
    end

    test "allows app origin CORS preflight on api host", %{conn: conn} do
      conn =
        conn
        |> Map.put(:host, "api.localhost")
        |> put_req_header("origin", BackfillWeb.Endpoint.url())
        |> put_req_header("access-control-request-method", "GET")
        |> put_req_header("access-control-request-headers", "authorization,content-type")
        |> options("/v1/accounts")

      assert response(conn, 204) == ""
      assert get_resp_header(conn, "access-control-allow-origin") == [BackfillWeb.Endpoint.url()]

      assert get_resp_header(conn, "access-control-allow-methods") == [
               "GET, POST, PUT, PATCH, DELETE, OPTIONS"
             ]

      assert get_resp_header(conn, "access-control-allow-headers") == [
               "authorization,content-type"
             ]
    end

    test "adds CORS headers to authenticated API responses", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> Map.put(:host, "api.localhost")
        |> put_req_header("origin", BackfillWeb.Endpoint.url())
        |> put_req_header("authorization", "Bearer #{client.token}")
        |> get("/v1/accounts")

      assert json_response(conn, 200)["object"] == "list"
      assert get_resp_header(conn, "access-control-allow-origin") == [BackfillWeb.Endpoint.url()]

      assert get_resp_header(conn, "access-control-expose-headers") == [
               "location, x-request-id, retry-after, idempotency-replayed"
             ]
    end

    test "does not serve legacy api-prefixed paths on api host", %{conn: conn} do
      conn =
        conn
        |> Map.put(:host, "api.localhost")
        |> get("/api/v1/accounts")

      assert response(conn, 404)
    end

    test "echoes request id in API error responses", %{conn: conn} do
      conn =
        conn
        |> Map.put(:host, "api.localhost")
        |> get("/v1/accounts")

      [request_id] = get_resp_header(conn, "x-request-id")

      assert request_id != ""
      assert json_response(conn, 401)["request_id"] == request_id
    end
  end
end
